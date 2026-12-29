import Foundation

enum CollectionKind: String, Codable, Sendable { case history = "History", voices = "Voices" }

struct Entry: Identifiable, Codable, Sendable {
    let id: UUID
    let kind: CollectionKind
    let date: Date
    let name: String
    let category: String
    let job: Job?
    let voiceStamp: Stamp?
    let emotionStamp: Stamp?
    let ownedRecordings: [String]
    var missingVoice: Bool { Self.missing(job?.voice,voiceStamp) }
    var missingEmotion: Bool { Self.missing(job?.reference,emotionStamp) }
    private static func missing(_ url: URL?, _ stamp: Stamp?) -> Bool {
        guard let url else { return false }
        return stamp?.matches(url) != true
    }
}

/// All mutable library operations are serialized. File removal is derived from
/// the validated directory ID, never from the original URLs inside a job.
actor Vault {
    static let standard = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IndexTTSMac/StudioV2")
    nonisolated let root: URL
    let countLimit: Int
    let byteLimit: Int
    private let fm = FileManager.default
    init(root: URL = Vault.standard, count: Int = 50, bytes: Int = 500_000_000) {
        self.root = root
        countLimit = count
        byteLimit = bytes
    }

    nonisolated func folder(_ kind: CollectionKind) -> URL { root.appendingPathComponent(kind.rawValue) }
    nonisolated func directory(_ item: Entry) -> URL { folder(item.kind).appendingPathComponent(item.id.uuidString) }
    nonisolated func audio(_ item: Entry) -> URL { directory(item).appendingPathComponent("audio.wav") }

    private func plain(_ url: URL, directory: Bool) -> Bool {
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_uid == getuid() else { return false }
        let type = info.st_mode & S_IFMT
        return directory ? type == S_IFDIR : type == S_IFREG && info.st_nlink == 1
    }

    private func ensure(_ kind: CollectionKind) throws {
        for path in [root,folder(kind)] {
            if !fm.fileExists(atPath:path.path) {
                try fm.createDirectory(at:path,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            }
            guard plain(path,directory:true), chmod(path.path,0o700) == 0 else { throw Failure("本地资料目录不安全或不可写") }
        }
    }

    private func inspect(_ dir: URL, kind: CollectionKind) throws -> (Entry,Int) {
        let meta = dir.appendingPathComponent("record.json")
        guard plain(dir,directory:true),plain(meta,directory:false), try Stamp(meta).size < 1_000_000 else {
            throw Failure("记录目录异常")
        }
        let entry = try JSONDecoder().decode(Entry.self,from:Data(contentsOf:meta))
        guard entry.kind == kind, entry.id.uuidString == dir.lastPathComponent,
              entry.name.count <= 80, entry.category.count <= 32,
              Set(entry.ownedRecordings).isSubset(of:["speaker.wav","emotion.wav"]),
              entry.ownedRecordings.count <= 2, (kind == .history) == (entry.job != nil) else {
            throw Failure("记录格式错误")
        }
        if let job = entry.job {
            guard job.voice != nil, job.output == audio(entry), job.voiceSpan != nil,
                  entry.ownedRecordings.allSatisfy({ name in
                      (name == "speaker.wav" ? job.voice : job.reference) == directory(entry).appendingPathComponent(name)
                  }),
                  job.reference == nil || job.emotionSpan != nil,
                  [job.voice,job.reference].compactMap({$0}).allSatisfy({$0.isFileURL && ($0.host ?? "").isEmpty})
            else { throw Failure("历史路径无效") }
            try job.validate()
        }
        var bytes = 0
        for name in ["record.json","audio.wav"] + entry.ownedRecordings {
            let file = dir.appendingPathComponent(name)
            guard plain(file,directory:false) else { throw Failure("记录音频缺失") }
            bytes += try Stamp(file).size
        }
        return (entry,bytes)
    }

    private func inventory(_ kind: CollectionKind) throws -> [(Entry,Int)] {
        try ensure(kind)
        return try fm.contentsOfDirectory(at:folder(kind),includingPropertiesForKeys:nil)
            .compactMap { url -> (Entry,Int)? in
                guard UUID(uuidString:url.lastPathComponent) != nil else { return nil }
                return try? inspect(url,kind:kind)
            }.sorted { $0.0.date > $1.0.date }
    }
    func list(_ kind: CollectionKind) throws -> [Entry] { try inventory(kind).map(\.0) }

    private func commit(_ item: Entry, staging: URL) throws {
        let meta = staging.appendingPathComponent("record.json")
        try JSONEncoder().encode(item).write(to:meta,options:.withoutOverwriting)
        let total = try fm.contentsOfDirectory(at:staging,includingPropertiesForKeys:nil)
            .reduce(0) { try $0 + Stamp($1).size }
        guard item.kind != .history || total <= byteLimit else { throw Failure("单条历史超过容量上限") }
        try fm.moveItem(at:staging,to:directory(item))
        _ = try inspect(directory(item),kind:item.kind)
    }

    func saveVoice(_ clip: Clip, name: String, category: String) throws -> Entry {
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 80, category.count <= 32, clip.selection.referenceOK,
              clip.current else { throw Failure("请检查音色名称、分类和参考选区") }
        try ensure(.voices)
        let staging = try stage(.voices)
        defer { try? fm.removeItem(at:staging) }
        try AudioFiles.write(clip.url,span:clip.selection,to:staging.appendingPathComponent("audio.wav"),reference:true,expected:clip.stamp)
        let item = Entry(id:UUID(),kind:.voices,date:Date(),name:title,category:category,
                         job:nil,voiceStamp:nil,emotionStamp:nil,ownedRecordings:[])
        try commit(item,staging:staging)
        return item
    }

    private func stage(_ kind: CollectionKind) throws -> URL {
        let temp = folder(kind).appendingPathComponent(".stage-"+UUID().uuidString)
        try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        return temp
    }

    func saveResult(_ original: Job, privateSources: Set<URL>) throws -> Entry {
        try original.validate()
        guard let output = original.output, original.voiceSpan != nil else { throw Failure("缺少输出或选区") }
        try ensure(.history)
        let id = UUID()
        let dest = folder(.history).appendingPathComponent(id.uuidString)
        let staging = try stage(.history)
        defer { try? fm.removeItem(at:staging) }
        try fm.copyItem(at:output,to:staging.appendingPathComponent("audio.wav"))
        var job = original
        job.output = dest.appendingPathComponent("audio.wav")
        var owned = [String]()
        func keep(_ url: inout URL?, _ name: String, _ captured: Stamp?) throws -> Stamp? {
            guard let src = url else { return nil }
            if privateSources.contains(src), captured?.matches(src) != false {
                let file = staging.appendingPathComponent(name)
                try fm.copyItem(at:src,to:file)
                guard captured?.matches(src) != false else {
                    try fm.removeItem(at:file)
                    return captured
                }
                url = dest.appendingPathComponent(name)
                owned.append(name)
                return try Stamp(file)
            }
            // Never substitute the post-generation identity for the one used
            // at synthesis time. Missing originals do not invalidate a result.
            return captured ?? (try? Stamp(src))
        }
        let voice = try keep(&job.voice,"speaker.wav",original.voiceStamp)
        let emotion = try keep(&job.reference,"emotion.wav",original.emotionStamp)
        job.voiceStamp = voice
        job.emotionStamp = emotion
        let item = Entry(id:id,kind:.history,date:Date(),name:String(original.script.prefix(42)),
                         category:"",job:job,voiceStamp:voice,emotionStamp:emotion,ownedRecordings:owned)
        try commit(item,staging:staging)
        var bytes = 0, count = 0
        for (old,size) in try inventory(.history).sorted(by:{ a,b in
            if a.0.id == id { return b.0.id != id }
            if b.0.id == id { return false }
            return a.0.date > b.0.date
        }) {
            count += 1
            bytes += size
            if count > countLimit || bytes > byteLimit { try remove(old) }
        }
        return item
    }

    func remove(_ item: Entry) throws {
        try ensure(item.kind)
        let dir = directory(item)
        let verified = try inspect(dir,kind:item.kind).0
        for name in ["audio.wav"] + verified.ownedRecordings + ["record.json"] {
            guard unlink(dir.appendingPathComponent(name).path) == 0 else { throw Failure("移除失败") }
        }
        // A foreign file in an otherwise valid record is deliberately left in place.
        _ = rmdir(dir.path)
    }
    func clearHistory() throws {
        for item in try list(.history) { try remove(item) }
    }
}

struct Sample: Identifiable, Sendable {
    let id: Int
    let text: String
    var voice: URL?
    var emotion: URL?
    var mode = 0
    var strength: Float = 1
    var levels = [Float](repeating:0,count:8)
    static let base = URL(fileURLWithPath:"/Applications/YZY启动器.app/Contents/Resources/python/examples")
    static let local = [
        Sample(id:101,text:"早上好，今天是十二月三十日。新的一天，从一杯热茶开始。",mode:2,levels:[0.3,0,0,0,0,0,0,0.35]),
        Sample(id:102,text:"午后的风穿过长廊，光影在木地板上慢慢移动。",mode:2,levels:[0,0,0,0,0,0.12,0,0.55]),
        Sample(id:103,text:"现在出发，去看看山的另一边！",mode:2,levels:[0.55,0,0,0,0,0,0.25,0])
    ]
    static func read(_ root: URL = base) throws -> [Sample] {
        guard try root.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw Failure("示例目录无效")
        }
        func file(_ name: String) throws -> URL {
            let path = root.appendingPathComponent(name)
            let canonical = path.resolvingSymlinksInPath()
            guard canonical.path == root.resolvingSymlinksInPath().appendingPathComponent(name).path,
                  try Stamp(path).size <= 32_000_000 else { throw Failure("示例路径或大小无效") }
            return path
        }
        let json = try file("cases.jsonl")
        guard try Stamp(json).size <= 256_000 else { throw Failure("示例清单过大") }
        let lines = try String(contentsOf:json,encoding:.utf8).split(whereSeparator:\.isNewline).prefix(10)
        guard lines.count == 10 else { throw Failure("未找到十组常规示例") }
        return try lines.enumerated().map { n,line in
            let row = try JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any] ?? [:]
            let name = String(format:"voice_%02d.wav",n+1)
            guard row["prompt_audio"] as? String == name, let mode = row["emo_mode"] as? Int,
                  (0...2).contains(mode), let text = row["text"] as? String, Script.issue(text) == nil else {
                throw Failure("示例格式不匹配")
            }
            func weight(_ key: String, _ fallback: Float) throws -> Float {
                if row[key] == nil { return fallback }
                guard let value = row[key] as? NSNumber, (0...1).contains(value.floatValue) else { throw Failure("示例权重错误") }
                return value.floatValue
            }
            var ref: URL?
            if mode == 1 {
                guard let value = row["emo_audio"] as? String, ["emo_hate.wav","emo_sad.wav"].contains(value) else {
                    throw Failure("情绪音频路径无效")
                }
                ref = try file(value)
            }
            return try Sample(id:n+1,text:text,voice:file(name),emotion:ref,mode:mode,
                              strength:weight("emo_weight",1),levels:(1...8).map{try weight("emo_vec_\($0)",0)})
        }
    }
}
