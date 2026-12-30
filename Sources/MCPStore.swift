import Foundation
import Darwin
import CryptoKit

struct MCPError: Error {
    let code: String
    init(_ code:String) { self.code = code }
}

struct DirectoryGrant: Codable, Equatable {
    let url: URL
    let device: Int32
    let inode: UInt64
    init(_ url:URL) throws {
        var s = stat()
        guard url.isFileURL, (url.host ?? "").isEmpty, lstat(url.path,&s)==0, s.st_mode & S_IFMT == S_IFDIR,
              url.standardizedFileURL.path == url.resolvingSymlinksInPath().path else { throw MCPError("OUTPUT_UNSAFE") }
        self.url = url
        device = s.st_dev
        inode = s.st_ino
    }
    func handle() throws -> Int32 {
        var s = stat()
        let fd = open(url.path,O_DIRECTORY|O_NOFOLLOW|O_RDONLY|O_CLOEXEC)
        guard fd >= 0 else { throw MCPError("OUTPUT_UNAVAILABLE") }
        guard fstat(fd,&s)==0, s.st_dev==device, s.st_ino==inode else {
            close(fd)
            throw MCPError("OUTPUT_CHANGED")
        }
        return fd
    }
}

struct VoiceGrant: Codable, Identifiable {
    let id: UUID
    let library: UUID?
    let label: String
    let expiry: Date?
    let stamp: Stamp
    var audio: URL {
        if let library {
            return Vault.standard.appendingPathComponent("Voices/\(library.uuidString)/audio.wav")
        }
        return LocalLock.runtime.appendingPathComponent(id.uuidString+".wav")
    }
    var valid: Bool {
        var s = stat()
        return (expiry.map { $0 > Date() } ?? true) &&
            lstat(audio.path,&s)==0 && s.st_mode & S_IFMT == S_IFREG && s.st_nlink==1 &&
            s.st_uid==getuid() && stamp.matches(audio)
    }
}

// Intent is on disk before any audio is encoded. Paths are derived from the ID,
// never from a directory listing or an arbitrary path stored in a receipt.
private struct ReferenceIntent: Codable {
    let id: UUID
    let device: Int32
    let inode: UInt64
    let birthSeconds: Int
    let birthNanos: Int
    let committed: Stamp?

    static let directory = LocalLock.runtime.appendingPathComponent("reference-intents")
    var record: URL { Self.directory.appendingPathComponent(id.uuidString+".json") }
    var target: URL { LocalLock.runtime.appendingPathComponent(id.uuidString+".wav") }
    var hidden: URL { LocalLock.runtime.appendingPathComponent(".ref-"+id.uuidString+".wav") }
    var blank: URL { LocalLock.runtime.appendingPathComponent(".ref-"+id.uuidString+".empty") }

    init(id:UUID, info:stat, committed:Stamp? = nil) {
        self.id = id
        device = info.st_dev
        inode = info.st_ino
        birthSeconds = info.st_birthtimespec.tv_sec
        birthNanos = info.st_birthtimespec.tv_nsec
        self.committed = committed
    }

    private func matches(_ info:stat) -> Bool {
        info.st_uid==getuid() && info.st_mode & S_IFMT == S_IFREG && info.st_nlink==1 &&
        device==info.st_dev && inode==info.st_ino &&
        birthSeconds==info.st_birthtimespec.tv_sec && birthNanos==info.st_birthtimespec.tv_nsec
    }

    private func persist() throws {
        try LocalLock.directory(Self.directory)
        try JSONEncoder().encode(self).write(to:record,options:.atomic)
    }

    static func stage(_ clip:Clip, lifetime:TimeInterval) throws -> VoiceGrant {
        let id = UUID()
        let blank = LocalLock.runtime.appendingPathComponent(".ref-"+id.uuidString+".empty")
        let fd = open(blank.path,O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else { throw MCPError("STORAGE_ERROR") }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd,&info)==0 else { throw MCPError("STORAGE_ERROR") }
        let intent = ReferenceIntent(id:id,info:info)
        do { try intent.persist() }
        catch { intent.removeOwned(blank); throw error }
        guard renamex_np(blank.path,intent.hidden.path,UInt32(RENAME_EXCL))==0 else { throw MCPError("STORAGE_ERROR") }
        try AudioFiles.write(clip.url,span:clip.selection,to:intent.hidden,reference:true,expected:clip.stamp,reserved:fd)
        guard lstat(intent.hidden.path,&info)==0, intent.matches(info),
              renamex_np(intent.hidden.path,intent.target.path,UInt32(RENAME_EXCL))==0 else { throw MCPError("STORAGE_ERROR") }
        let audio = try AudioFiles.open(intent.target)
        guard Span.referenceFrames(rate:audio.processingFormat.sampleRate).contains(audio.length) else { throw MCPError("INVALID_VOICE") }
        return VoiceGrant(id:id,library:nil,label:"临时音色 "+id.uuidString.prefix(6),
                          expiry:Date().addingTimeInterval(lifetime),stamp:try Stamp(intent.target))
    }

    // Include the original v1 grant stamp before atomically removing a grant.
    // A failed unlink or interrupted cleanup can then be retried on next use.
    static func retire(_ voice:VoiceGrant) throws -> Self? {
        var s = stat()
        guard lstat(voice.audio.path,&s)==0 else {
            if errno==ENOENT { return nil }
            throw MCPError("STORAGE_ERROR")
        }
        guard s.st_mode & S_IFMT == S_IFREG, s.st_uid==getuid(), voice.stamp.matches(voice.audio) else { return nil }
        let intent = Self(id:voice.id,info:s,committed:voice.stamp)
        try intent.persist()
        return intent
    }

    @discardableResult private func removeOwned(_ file:URL) -> Bool {
        var info = stat()
        guard lstat(file.path,&info)==0 else { return errno==ENOENT }
        guard matches(info), committed?.matches(file) != false else { return false }
        return unlink(file.path)==0 || errno==ENOENT
    }
    func clean() {
        // At most one location can contain this inode. A foreign file at a
        // different location must not prevent removing our own file.
        let results = (committed == nil ? [blank,hidden,target] : [target]).map(removeOwned)
        if results.allSatisfy({$0}) { unlink(record.path) }
    }

    // Caller owns both the import lock and the policy lock, in that order.
    static func recover(_ policy:MCPPolicy) {
        var s = stat()
        guard lstat(directory.path,&s)==0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid==getuid(),
              let entries = try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) else { return }
        let protected = Set(policy.voices.map(\.id))
        for file in entries {
            guard file.pathExtension=="json", let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent==id.uuidString+".json", lstat(file.path,&s)==0,
                  s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1, s.st_uid==getuid(), s.st_size<4096,
                  let data = try? Data(contentsOf:file), let intent = try? JSONDecoder().decode(Self.self,from:data),
                  intent.id==id else { continue }
            if protected.contains(id) { unlink(file.path) }
            else { intent.clean() }
        }
    }
}

struct MCPPolicy: Codable {
    var enabled = false
    var revision = UUID()
    var project: DirectoryGrant?
    var voices = [VoiceGrant]()
    static let managed = LocalLock.root.appendingPathComponent("MCPOutputs")
    private static let file = LocalLock.runtime.appendingPathComponent("policy.json")

    static func read() throws -> Self {
        var s = stat()
        guard lstat(file.path,&s)==0 else {
            if errno==ENOENT { return Self() }
            throw MCPError("CONFIG_ERROR")
        }
        guard s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1, s.st_uid==getuid(), s.st_size < 256_000 else {
            throw MCPError("CONFIG_ERROR")
        }
        return try JSONDecoder().decode(Self.self,from:Data(contentsOf:file))
    }

    #if MCP_TESTS
    static var afterPolicyCommit: (() -> Void)?
    #endif
    @discardableResult static func update(_ change:(inout Self)throws->Void) throws -> Self {
        guard let lock = LocalLock("preferences") else { throw MCPError("CONFIG_BUSY") }
        defer { withExtendedLifetime(lock) {} }
        var config = try read()
        let old = config
        config.voices.removeAll { $0.expiry.map { $0 <= Date() } ?? false }
        try change(&config)
        if old.enabled != config.enabled || old.project != config.project { config.revision = UUID() }
        guard config.voices.count <= 64 else { throw MCPError("VOICE_LIMIT") }
        let retiring = try old.voices.filter { voice in
            voice.library == nil && !config.voices.contains(where:{$0.id==voice.id})
        }.compactMap(ReferenceIntent.retire)
        try JSONEncoder().encode(config).write(to:file,options:.atomic)
        #if MCP_TESTS
        afterPolicyCommit?()
        #endif
        retiring.forEach { $0.clean() }
        return config
    }
    static func grant(_ entry:Entry) throws {
        guard entry.kind == .voices, entry.name.utf8.count <= 512 else { throw MCPError("INVALID_VOICE") }
        let file = Vault.standard.appendingPathComponent("Voices/\(entry.id.uuidString)/audio.wav")
        let item = VoiceGrant(id:UUID(),library:entry.id,label:entry.name,expiry:nil,stamp:try Stamp(file))
        guard item.valid else { throw MCPError("INVALID_VOICE") }
        try update { p in
            p.voices.removeAll { $0.library==entry.id }
            p.voices.append(item)
        }
    }
    static func grantTemporary(_ clips:[Clip], lifetime:TimeInterval = 7200) throws {
        guard (1...16).contains(clips.count) else { throw MCPError("VOICE_LIMIT") }
        guard let importing = LocalLock("reference-import") else { throw MCPError("CONFIG_BUSY") }
        defer { withExtendedLifetime(importing) { recoverReferences() } }
        // Make a healthy policy durable before creating the first staging file.
        if !FileManager.default.fileExists(atPath:file.path) { try update { _ in } }
        let policy = try read()
        guard policy.voices.count+clips.count<=64 else { throw MCPError("VOICE_LIMIT") }
        let items = try clips.map { try ReferenceIntent.stage($0,lifetime:lifetime) }
        try update { $0.voices += items }
    }
    private static func recoverReferences() {
        guard let lock = LocalLock("preferences") else { return }
        defer { withExtendedLifetime(lock) {} }
        guard FileManager.default.fileExists(atPath:file.path), let config = try? read() else { return }
        ReferenceIntent.recover(config)
    }
    static func expire() {
        if let config = try? read(), config.voices.contains(where:{ ($0.expiry ?? .distantFuture) <= Date() }) {
            _ = try? update { _ in }
        }
        var info = stat()
        guard lstat(ReferenceIntent.directory.path,&info)==0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid==getuid(), (try? FileManager.default.contentsOfDirectory(atPath:ReferenceIntent.directory.path).isEmpty)==false,
              let importing = LocalLock("reference-import") else { return }
        withExtendedLifetime(importing) { recoverReferences() }
    }
    func destination() throws -> DirectoryGrant {
        if let project { return project }
        try LocalLock.directory(Self.managed)
        return try DirectoryGrant(Self.managed)
    }
    static func configuration(_ executable:URL) throws -> String {
        let value = ["mcpServers":["indextts":["command":executable.path,"args":["--mcp"]] as [String:Any]]]
        return String(decoding:try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.withoutEscapingSlashes]),as:UTF8.self)
    }
}

// Four fixed locks make admission atomic without enumerating and then creating jobs.
final class MCPTicket {
    struct State: Codable, Identifiable {
        let id: UUID
        let phase: String
        var cancel: URL { LocalLock.runtime.appendingPathComponent(id.uuidString+".cancel") }
        func interrupt() throws {
            try Data().write(to:cancel,options:.withoutOverwriting)
            if !MCPTicket.active().contains(where:{$0.id==id}) { unlink(cancel.path) }
        }
    }
    let lock: LocalLock
    let folder: URL
    let slot: URL
    let id = UUID()
    var state: State { State(id:id,phase:"queued") }
    static func path(_ i:Int) -> URL { LocalLock.runtime.appendingPathComponent("slot-\(i).json") }
    static func info(_ i:Int) -> State? {
        var s = stat()
        guard lstat(path(i).path,&s)==0, s.st_mode & S_IFMT == S_IFREG, s.st_size<1024,
              let bytes = try? Data(contentsOf:path(i)) else { return nil }
        return try? JSONDecoder().decode(State.self,from:bytes)
    }
    static func active() -> [State] {
        (0..<4).compactMap { i in
            guard let value = info(i), LocalLock("slot-\(i)") == nil else { return nil }
            return value
        }
    }
    static func reclaimAbandoned() {
        for i in 0..<4 where info(i) != nil {
            guard let lease = LocalLock("slot-\(i)") else { continue }
            defer { withExtendedLifetime(lease) {} }
            if let old = info(i) {
                try? FileManager.default.removeItem(at:LocalLock.runtime.appendingPathComponent("work-"+old.id.uuidString))
                unlink(old.cancel.path)
                unlink(path(i).path)
            }
        }
    }
    static func reserve() throws -> MCPTicket {
        for i in 0..<4 {
            if let lease = LocalLock("slot-\(i)") { return try MCPTicket(i,lease) }
        }
        throw MCPError("ENGINE_BUSY")
    }
    private init(_ i:Int,_ lease:LocalLock) throws {
        lock = lease
        slot = Self.path(i)
        folder = LocalLock.runtime.appendingPathComponent("work-"+id.uuidString)
        if let old = Self.info(i) {
            // Only reclaim a dead owner's private scratch, never an output directory.
            try? FileManager.default.removeItem(at:LocalLock.runtime.appendingPathComponent("work-"+old.id.uuidString))
            unlink(old.cancel.path)
        }
        try set("queued")
        try LocalLock.directory(folder)
    }
    func set(_ phase:String) throws {
        try JSONEncoder().encode(State(id:id,phase:phase)).write(to:slot,options:.atomic)
    }
    deinit {
        try? FileManager.default.removeItem(at:folder)
        unlink(state.cancel.path)
        unlink(slot.path)
    }
}

struct MCPItem: Codable {
    let index: Int
    var seed: String
    var status = "pending"
    var error: String?
    var file: String?
    var duration: Double?
    var sha256: String?
}
struct MCPManifest: Codable {
    let job_id: UUID
    var status = "queued"
    var items: [MCPItem]
    var error: String?
}

// Work relative to an open directory descriptor, including on another volume.
// Only recorded, unmodified files in managed output are eligible for rotation.
final class MCPOutput {
    struct Receipt: Codable {
        let created: Date
        let dir: DirectoryGrant
        var stamps: [String:Stamp] = [:]
    }
    let fd: Int32
    var receipt: Receipt
    let managed: Bool
    let ledger: URL
    var url: URL { receipt.dir.url }
    static let records = LocalLock.runtime.appendingPathComponent("receipts")
    init(_ base:DirectoryGrant, id:UUID, managed:Bool) throws {
        let parent = try base.handle()
        defer { close(parent) }
        let name = id.uuidString
        guard mkdirat(parent,name,0o700)==0 else { throw MCPError("OUTPUT_UNAVAILABLE") }
        let folder = try DirectoryGrant(base.url.appendingPathComponent(name))
        var st = stat()
        guard fstatat(parent,name,&st,AT_SYMLINK_NOFOLLOW)==0, st.st_dev==folder.device, st.st_ino==folder.inode else { throw MCPError("OUTPUT_CHANGED") }
        fd = try folder.handle()
        self.managed = managed
        receipt = Receipt(created:Date(),dir:folder)
        ledger = Self.records.appendingPathComponent(name+".json")
    }
    deinit { close(fd) }

    private func write(_ data:Data, _ name:String, beforeCommit:() throws -> Void = {}) throws {
        let tmp = "."+UUID().uuidString
        let out = openat(fd,tmp,O_CREAT|O_EXCL|O_WRONLY|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard out>=0 else { throw MCPError("OUTPUT_UNAVAILABLE") }
        defer { close(out); unlinkat(fd,tmp,0) }
        try FileHandle(fileDescriptor:out,closeOnDealloc:false).write(contentsOf:data)
        let current = try receipt.dir.handle()
        close(current)
        let target = url.appendingPathComponent(name)
        let prior = receipt.stamps[name]
        if let prior {
            var st = stat()
            guard name=="manifest.json", fstatat(fd,name,&st,AT_SYMLINK_NOFOLLOW)==0,
                  st.st_mode & S_IFMT == S_IFREG, st.st_nlink==1, prior.matches(target) else { throw MCPError("OUTPUT_CHANGED") }
        }
        try beforeCommit()
        guard renameatx_np(fd,tmp,fd,name,prior == nil ? UInt32(RENAME_EXCL) : 0)==0 else { throw MCPError("OUTPUT_CONFLICT") }
        receipt.stamps[name] = try Stamp(target)
        if managed {
            try LocalLock.directory(Self.records)
            try JSONEncoder().encode(receipt).write(to:ledger,options:.atomic)
        }
    }
    func publish(_ file:URL, item:inout MCPItem, beforeCommit:() throws -> Void = {}) throws {
        let frames = try WaveJoin.frames(file)
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        let name = String(format:"%02d.wav",item.index)
        let digest = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        try write(data,name,beforeCommit:beforeCommit)
        item.file = name
        item.duration = Double(frames)/22050
        item.sha256 = digest
        item.status = "completed"
    }
    func save(_ manifest:MCPManifest) throws { try write(JSONEncoder().encode(manifest),"manifest.json") }

    static func rotate(now:Date = Date(), limit:Int = 500_000_000) {
        guard let lease = LocalLock("rotation"), let files = try? FileManager.default.contentsOfDirectory(at:records,includingPropertiesForKeys:nil) else { return }
        defer { withExtendedLifetime(lease) {} }
        let live = Set(MCPTicket.active().map(\.id))
        let entries = files.compactMap { file -> (URL,Receipt,UUID)? in
            guard let id = UUID(uuidString:file.deletingPathExtension().lastPathComponent), file.pathExtension=="json",
                  let size = try? Stamp(file).size, size<65536, let data = try? Data(contentsOf:file),
                  let r = try? JSONDecoder().decode(Receipt.self,from:data),
                  r.dir.url.path == MCPPolicy.managed.appendingPathComponent(id.uuidString).path else { return nil }
            return (file,r,id)
        }.sorted { $0.1.created > $1.1.created }
        var total = 0
        for (file,r,id) in entries {
            total += r.stamps.values.reduce(0) { $0 + $1.size }
            guard !live.contains(id), total>limit || now.timeIntervalSince(r.created)>604800 else { continue }
            if let fd = try? r.dir.handle() {
                defer { close(fd) }
                for (key,stamp) in r.stamps where key=="manifest.json" || (1...16).contains(where:{ String(format:"%02d.wav",$0)==key }) {
                    if stamp.matches(r.dir.url.appendingPathComponent(key)) { unlinkat(fd,key,0) }
                }
                rmdir(r.dir.url.path)
            }
            unlink(file.path)
        }
    }
}
