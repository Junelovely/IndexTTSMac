import Foundation
import Darwin

struct ModelProgress: Sendable {
    let label: String
    var received = 0
    var total = 0
    var rate = 0.0
}

private final class StreamTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // All delegate calls run on one serial queue. Only cancellation races startup.
    private let lock = NSLock()
    private var active: URLSessionDataTask?
    private var stopped = false
    private var continuation: CheckedContinuation<Void,Error>?
    private var failure: Error?
    private let file: FileHandle
    private let source: ModelSource
    private let emit: @Sendable (Int,Double)->Void
    private var position: Int
    private var checkpoint: Int
    private var stamp = ProcessInfo.processInfo.systemUptime
    private var speed = 0.0
    init(_ source: ModelSource, file: FileHandle, offset: Int, emit: @escaping @Sendable (Int,Double)->Void) {
        self.file = file
        self.source = source
        self.position = offset
        self.checkpoint = offset
        self.emit = emit
    }

    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void,Error>) in
                let config = URLSessionConfiguration.ephemeral
                config.timeoutIntervalForRequest = 50
                config.timeoutIntervalForResource = 24*3600
                config.urlCache = nil
                config.httpCookieStorage = nil
                let session = URLSession(configuration:config,delegate:self,delegateQueue:nil)
                var url = source.url
                if let first = source.first {
                    url.append(queryItems:[URLQueryItem(name:"part",value:String(first+position))])
                }
                var request = URLRequest(url:url)
                request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
                request.setValue(source.range(from:position),forHTTPHeaderField:"Range")
                let task = session.dataTask(with:request)
                lock.lock()
                continuation = cont
                active = task
                if stopped { task.cancel() } else { task.resume() }
                lock.unlock()
            }
        } onCancel: {
            self.lock.lock()
            self.stopped = true
            self.active?.cancel()
            self.lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?)->Void) {
        guard request.url?.scheme == "https" || (source.url.scheme == "http" && request.url?.host == "127.0.0.1")
        else { completionHandler(nil); return }
        var next = request
        next.setValue(source.range(from:position),forHTTPHeaderField:"Range")
        next.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition)->Void) {
        do {
            guard let http = response as? HTTPURLResponse else { throw Failure("无法识别下载响应") }
            switch http.statusCode {
            case 206:
                guard http.value(forHTTPHeaderField:"Content-Range") == "bytes \((source.first ?? 0)+position)-\((source.first ?? 0)+source.size-1)/\(source.full ?? source.size)"
                else { throw Failure("续传范围不匹配，已保留进度") }
            case 200:
                guard source.first == nil else { throw Failure("网络未提供指定的文件分段，请更换网络后重试") }
            default: throw Failure("下载服务返回 HTTP \(http.statusCode)，请稍后重试")
            }
            let offset = http.statusCode == 200 ? 0 : position
            guard response.expectedContentLength < 0 || response.expectedContentLength == source.size-offset,
                  response.mimeType != "text/html" else { throw Failure("下载内容与文件清单不符") }
            if offset != position {
                try file.truncate(atOffset:0)
                position = 0
                checkpoint = 0
            }
            try file.seek(toOffset:UInt64(position))
            stamp = ProcessInfo.processInfo.systemUptime
            completionHandler(.allow)
        } catch { failure = error; completionHandler(.cancel) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard data.count <= source.size-position else { throw Failure("下载超过预期大小") }
            try file.write(contentsOf:data)
            position += data.count
            let now = ProcessInfo.processInfo.systemUptime
            if now-stamp >= 0.35 || position == source.size {
                let current = Double(position-checkpoint)/max(0.05,now-stamp)
                speed = speed == 0 ? current : speed*0.72 + current*0.28
                stamp = now
                checkpoint = position
                emit(position,speed)
            }
        } catch { failure = error; dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        session.finishTasksAndInvalidate()
        lock.lock()
        let cancelled = stopped
        active = nil
        let cont = continuation
        continuation = nil
        lock.unlock()
        if cancelled { cont?.resume(throwing:CancellationError()) }
        else if let cause = failure ?? error { cont?.resume(throwing:cause) }
        else if position != source.size { cont?.resume(throwing:Failure("连接中断，请继续下载")) }
        else { cont?.resume() }
    }
}

enum ModelInstaller {
    typealias Report = @Sendable (ModelProgress)->Void
    static let fm = FileManager.default

    private static func length(_ path: URL, privateFile: Bool = false) throws -> Int? {
        var s = stat()
        if lstat(path.path,&s) != 0 {
            if errno == ENOENT { return nil }
            throw Failure("文件无法访问，请检查磁盘与目录权限")
        }
        guard (s.st_mode & S_IFMT) == S_IFREG, !privateFile || (s.st_nlink == 1 && s.st_uid == getuid())
        else { throw Failure("发现异常文件或链接，请另选目录") }
        return Int(s.st_size)
    }

    private static func openFile(_ path: URL, exclusive: Bool) throws -> FileHandle {
        let fd = Darwin.open(path.path,O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | (exclusive ? O_EXCL : 0),0o600)
        guard fd >= 0 else { throw Failure("无法创建临时文件，请检查权限和剩余空间") }
        var info = stat()
        guard fstat(fd,&info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1, info.st_uid == getuid()
        else { Darwin.close(fd); throw Failure("暂存路径异常，请另选目录") }
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }

    private static func fetch(_ source: ModelSource, to path: URL, update: @escaping @Sendable (Int,Double)->Void) async throws {
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                let f = try openFile(path,exclusive:false)
                defer { try? f.close() }
                let offset = Int(try f.seekToEnd())
                guard offset <= source.size else { throw Failure("暂存文件大小异常，请另选目录") }
                update(offset,0)
                if offset < source.size {
                    try await StreamTransfer(source,file:f,offset:offset,emit:update).start()
                    try f.synchronize()
                }
                return
            } catch let error as URLError where attempt < 2 {
                if error.code == .notConnectedToInternet { throw error }
                try await Task.sleep(nanoseconds:UInt64(attempt+1)*1_500_000_000)
            }
        }
    }

    static func install(_ assets: [ModelAsset], at folder: URL, report: @escaping Report) async throws {
        try Task.checkCancellation()
        if folder.path.hasPrefix("/Volumes/") {
            let components = folder.pathComponents
            guard components.count >= 3, fm.fileExists(atPath:"/Volumes/"+components[2]) else { throw Failure("请先连接外置磁盘") }
        }
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let fd = Darwin.open(folder.path,O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("请指定实际的可读写目录") }
        defer { Darwin.close(fd) }
        guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { throw Failure("此目录正在准备模型，请稍后再试") }
        let cache = folder.appendingPathComponent(".IndexTTSMac-Downloads",isDirectory:true)
        var pending = [ModelAsset]()
        for asset in assets {
            try Task.checkCancellation()
            let file = folder.appendingPathComponent(asset.name)
            if let n = try length(file) {
                report(ModelProgress(label:"检查已有文件 · "+asset.name))
                guard n == asset.size, try ModelAsset.digest(file) == asset.sha else {
                    throw Failure("\(asset.name) 与当前版本不匹配。请另选目录或移走该文件，原件已保留。")
                }
            } else { pending.append(asset) }
        }
        if pending.isEmpty { return }
        if mkdir(cache.path,0o700) != 0 && errno != EEXIST { throw Failure("无法创建下载目录，请检查写入权限") }
        var s=stat()
        guard lstat(cache.path,&s)==0, (s.st_mode & S_IFMT)==S_IFDIR, s.st_uid == getuid()
        else { throw Failure("下载目录不是有效的本地目录") }
        let total = pending.flatMap(\.inputs).reduce(0){ $0 + $1.size }
        func part(_ source: ModelSource) -> URL { cache.appendingPathComponent(source.sha+".part") }
        func pendingOutput(_ asset: ModelAsset) -> URL {
            cache.appendingPathComponent(asset.sha+".assembling")
        }
        var remaining = 0, peak = 0
        for asset in pending {
            // Only discard our deterministic, incomplete output after a forced quit.
            let stale = pendingOutput(asset)
            if asset.parts != nil, try length(stale,privateFile:true) != nil { try fm.removeItem(at:stale) }
            for source in asset.inputs {
                let n = try length(part(source),privateFile:true) ?? 0
                guard n <= source.size else { throw Failure("暂存文件过大，请另选目录") }
                remaining += source.size-n
            }
            peak = max(peak,remaining+(asset.parts == nil ? 0 : asset.size))
            if asset.parts != nil { remaining += asset.size-asset.inputs.reduce(0){$0+$1.size} }
        }
        let available = try folder.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity
        if let available, available < peak + 100_000_000 {
            throw Failure("空间不足，至少需要 "+ByteCountFormatter.string(fromByteCount:Int64(peak+100_000_000),countStyle:.file)+"。请更换保存位置。")
        }
        var done = 0
        for (index,asset) in pending.enumerated() {
            let label = "\(index+1) / \(pending.count) · "+asset.name
            let local = asset.inputs.map(part)
            for (source,file) in zip(asset.inputs,local) {
                let base = done
                try await fetch(source,to:file) { count,speed in
                    report(ModelProgress(label:label,received:base+count,total:total,rate:speed))
                }
                done += source.size
                report(ModelProgress(label:"校验下载 · "+asset.name,received:done,total:total))
                guard try ModelAsset.digest(file) == source.sha else {
                    try fm.removeItem(at:file)
                    throw Failure("下载校验失败，已清除损坏的临时文件。请重试。")
                }
            }
            let temp = pendingOutput(asset)
            var created = false
            defer { if created { try? fm.removeItem(at:temp) } }
            let ready: URL
            if asset.parts != nil {
                report(ModelProgress(label:"整理模型 · "+asset.name,received:done,total:total))
                let out = try openFile(temp,exclusive:true)
                created = true
                defer { try? out.close() }
                try asset.assemble(local,into:out)
                try out.synchronize()
                guard try ModelAsset.digest(temp) == asset.sha else { throw Failure("模型转换校验失败 · "+asset.name) }
                ready = temp
            } else {
                guard asset.inputs.count == 1, asset.inputs[0].sha == asset.sha else { throw Failure("模型校验清单不符") }
                ready = local[0]
            }
            try Task.checkCancellation()
            let destination = folder.appendingPathComponent(asset.name)
            guard renamex_np(ready.path,destination.path,UInt32(RENAME_EXCL)) == 0 else {
                throw Failure("保存失败，请检查目标文件是否已存在及磁盘权限。")
            }
            created = false
            if asset.parts != nil { for path in local { try? fm.removeItem(at:path) } }
        }
        _ = rmdir(cache.path)
    }
}
