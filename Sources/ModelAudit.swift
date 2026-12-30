import Foundation
import CryptoKit
import Darwin

// Shared by the lightweight startup check and the strict worker. Only the
// latter reads every weight. No successful digest is cached between jobs.
enum ModelAudit {
    private static let layout: [(String,String,Int)] = [
        ("config.json","cfg",2440), ("bigvgan.safetensors","vgan",448842303),
        ("gpt.safetensors","gpt",3463998258), ("s2mel.safetensors","mel",414608296),
        ("tokenizer.model","tok",475997), ("vq2emb.safetensors","vq",299276),
        ("campplus_mlx.safetensors","camp",27817792), ("semantic_codec_mlx.safetensors","codec",88755704),
        ("w2vbert_mlx.safetensors","bert",1644984688), ("emotion.safetensors","emo",429976),
        ("w2vbert_stats.safetensors","stats",8328)
    ]
    struct Item: Sendable {
        let file: URL
        let tag: String
        let size: Int
        let digest: String
        let identity: Stamp.Identity
        var name: String { file.lastPathComponent }

        func check() throws {
            guard try ModelAudit.identity(file,size:size) == identity else { throw Failure("校验时 \(name) 已变更，请重试") }
        }
    }
    struct Sample: Sendable {
        let tag: String
        var read: UInt64 = 0
        var sha: UInt64 = 0
    }
    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format:"%02x",$0) }.joined()
    }
    static func manifest(_ resources: URL) throws -> [String] {
        var result = [String]()
        let groups = [("main","a3d756b4fc4932a49bdd14b1266974a85e2b49d526ea77b43d9593db2f3f782f",6),
                      ("converted","9977df44187b75ed7525b9d106ee65d029a93105d0388a77fe36a6d523731c67",5)]
        for (name,expected,count) in groups {
            guard let bytes = try? Data(contentsOf:resources.appendingPathComponent(name+".sha256")),
                  hex(SHA256.hash(data:bytes)) == expected else { throw Failure("内置校验清单损坏，请重新构建应用") }
            let lines = String(decoding:bytes,as:UTF8.self).split(separator:"\n")
            guard lines.count == count else { throw Failure("内置校验清单不完整") }
            for line in lines {
                let pair = line.split(separator:" ")
                guard pair.count == 2, pair[1] == layout[result.count].0 else { throw Failure("模型文件名不匹配") }
                result.append(String(pair[0]))
            }
        }
        return result
    }

    private static func stamp(_ st: stat) -> Stamp.Identity {
        let m = st.st_mtimespec, c = st.st_ctimespec
        return Stamp.Identity(device:st.st_dev,inode:st.st_ino,modifiedSeconds:m.tv_sec,modifiedNanos:m.tv_nsec,
                              changedSeconds:c.tv_sec,changedNanos:c.tv_nsec)
    }
    private static func identity(_ url: URL,size: Int) throws -> Stamp.Identity {
        var st = stat()
        guard lstat(url.path,&st) == 0 else {
            throw Failure("无法读取 \(url.lastPathComponent)，请检查磁盘连接或导入完整模型。")
        }
        guard st.st_mode & S_IFMT == S_IFREG, st.st_size == size else {
            throw Failure("\(url.lastPathComponent) 类型或大小不符，请重新导入或下载完整模型。")
        }
        return stamp(st)
    }
    static func inspect(_ dir: URL, hashes: [String]) throws -> [Item] {
        guard hashes.count == layout.count else { throw Failure("清单项数不符") }
        return try zip(layout,hashes).map { spec, hash in
            let (name,tag,size) = spec
            let url = dir.appendingPathComponent(name)
            return Item(file:url,tag:tag,size:size,digest:hash,identity:try identity(url,size:size))
        }
    }

    static func preflight(_ dir: URL, resources: URL) throws {
        struct Config: Decodable {
            struct GPT: Decodable { let model_dim, layers: Int }
            let gpt: GPT
            let version: Double
            let sample_rate: Int
            let quantize_bits: Int?
        }
        let items = try inspect(dir,hashes:manifest(resources))
        let cfg = items[0]
        // Read and pin just the 2440-byte config, even on a disconnected or
        // concurrently replaced directory. Weights are never opened here.
        var data = Data(count:cfg.size)
        try data.withUnsafeMutableBytes { buffer in
            try withFile(cfg) { fd in
                var offset = 0
                while offset < cfg.size {
                    let n = try chunk(fd,buffer.baseAddress!.advanced(by:offset),cfg.size-offset,cfg.name)
                    guard n > 0 else { throw Failure("config.json 读取不完整") }
                    offset += n
                }
            }
        }
        guard hex(SHA256.hash(data:data)) == cfg.digest,
              let config = try? JSONDecoder().decode(Config.self,from:data),
              config.version == 2, config.sample_rate == 22050, config.quantize_bits == nil,
              config.gpt.model_dim == 1280, config.gpt.layers == 24 else { throw Failure("config.json 与标准 FP32 版本不匹配") }
    }

    private static func withFile(_ item: Item, _ body: (Int32) throws -> Void) throws {
        let fd = open(item.file.path,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw Failure("无法读取 \(item.name)，请检查模型目录和访问权限") }
        defer { close(fd) }
        var st = stat()
        func validate() throws {
            guard fstat(fd,&st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size == item.size,
                  stamp(st) == item.identity else { throw Failure("校验时 \(item.name) 已变更，请重试") }
        }
        try validate()
        try body(fd)
        try validate()
        try item.check()
    }
    private static func chunk(_ fd: Int32,_ address: UnsafeMutableRawPointer,_ count: Int,_ name: String) throws -> Int {
        while true {
            let n = Darwin.read(fd,address,count)
            if n >= 0 { return n }
            if errno != EINTR { throw Failure("\(name) 读取失败，请检查磁盘连接") }
        }
    }
    static func lanes(_ items: [Item]) -> Int {
        guard ProcessInfo.processInfo.environment["INDEXTTS_SERIAL_VERIFY"] != "1",
              let first = items.first, items.count == layout.count,
              items.allSatisfy({ $0.identity.device == first.identity.device }),
              let v = try? first.file.resourceValues(forKeys:[.volumeIsInternalKey,.volumeIsLocalKey,.volumeIsRemovableKey]),
              v.volumeIsInternal == true, v.volumeIsLocal == true, v.volumeIsRemovable == false else { return 1 }
        var fs = statfs()
        guard statfs(first.file.path,&fs) == 0,
              withUnsafeBytes(of:fs.f_fstypename,{ $0.prefix(5).elementsEqual("apfs\0".utf8) }) else { return 1 }
        return 2
    }

    // Each lane owns its buffer and SHA state. No partially verified result
    // escapes a failure, including a peer finishing after the first error.
    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var samples = [Sample]()
        private var failure: Error?
        var stopped: Bool { lock.withLock { failure != nil } }
        func append(_ result: Result<[Sample],Error>) {
            lock.withLock {
                switch result {
                case .failure(let error): if failure == nil { failure = error }
                case .success(let rows): samples += rows
                }
            }
        }
        func collect() throws -> [Sample] {
            try lock.withLock {
                if let failure { throw failure }
                return samples
            }
        }
    }

    static func scan(_ items: [Item], lanes: Int, profile: Bool, progress: @Sendable (String) -> Void) throws -> [Sample] {
        guard lanes == 2 else { return try sequential(items,profile:profile,progress:progress) }
        let sorted = items.sorted { $0.size > $1.size }
        // In the pinned set GPT is larger than all ten other files combined.
        let queues = [Array(sorted.prefix(1)), Array(sorted.dropFirst())]
        let result = Results()
        DispatchQueue.concurrentPerform(iterations:2) { i in
            result.append(Result { try sequential(queues[i],profile:profile,progress:progress,peer:result) })
        }
        return try result.collect()
    }
    private static func sequential(_ items: [Item], profile: Bool, progress: (String) -> Void, peer: Results? = nil) throws -> [Sample] {
        let capacity = 1024*1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount:capacity,alignment:4096)
        defer { buffer.deallocate() }
        var samples = [Sample]()
        for item in items {
            let name = item.name
            progress("校验 " + name)
            var sample = Sample(tag:item.tag)
            try withFile(item) { fd in
                var hash = SHA256()
                var total = 0
                while true {
                    if peer?.stopped == true { throw CancellationError() }
                    let start = profile ? DispatchTime.now().uptimeNanoseconds : 0
                    let n = try chunk(fd,buffer,capacity,name)
                    let middle = profile ? DispatchTime.now().uptimeNanoseconds : 0
                    if profile { sample.read += middle-start }
                    if n == 0 { break }
                    total += n
                    guard total <= item.size else { throw Failure("\(name) 长度异常") }
                    hash.update(bufferPointer:UnsafeRawBufferPointer(start:buffer,count:n))
                    if profile { sample.sha += DispatchTime.now().uptimeNanoseconds-middle }
                }
                guard total == item.size, hex(hash.finalize()) == item.digest else {
                    throw Failure("\(name) 校验失败，请移走损坏文件并重新准备。")
                }
            }
            if profile { samples.append(sample) }
        }
        return samples
    }
}
