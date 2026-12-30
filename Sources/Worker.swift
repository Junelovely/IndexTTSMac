import Foundation
import Darwin

/// A single serial owner spawns, signals and reaps this exact child. No Foundation
/// Process reaper or delayed PID-based callbacks can race signal delivery.
final class Worker: @unchecked Sendable {
    struct Exit {
        let success: Bool
        let diagnostic: String
        let safeToClean: Bool
    }
    private let watchParent: Bool
    private let idleLimit:Duration
    init(watchParent: Bool = false, idleLimit:Duration = .seconds(900)) {
        self.watchParent = watchParent
        self.idleLimit = idleLimit
    }
    private let lock = NSLock()
    private var stopRequested = false
    private var stopping: Bool { lock.withLock { stopRequested } }
    func cancel() { lock.withLock { stopRequested = true } }

    func start(executable: URL, request: URL, onLine: @escaping @MainActor @Sendable (String) -> Void,
               completion: @escaping @MainActor @Sendable (Exit) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let result: Exit
            do {
                result = try run(executable: executable, request: request) { line in
                    DispatchQueue.main.async { onLine(line) }
                }
            } catch {
                result = Exit(success:false, diagnostic:"无法启动推理子进程，请检查应用完整性", safeToClean:true)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func spawn(_ path: String, _ request: String, out: Int32, err: Int32) throws -> pid_t {
        func check(_ code: Int32) throws {
            if code != 0 { throw Failure("无法启动子进程") }
        }
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        try check(posix_spawn_file_actions_adddup2(&actions,out,STDOUT_FILENO))
        try check(posix_spawn_file_actions_adddup2(&actions,err,STDERR_FILENO))
        var attr: posix_spawnattr_t?
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        var mask = sigset_t()
        try check(posix_spawnattr_setsigmask(&attr,&mask))
        try check(posix_spawnattr_setflags(&attr,Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK)))
        var args = ([path,"--job",request] + (watchParent ? ["--watch-parent",String(getpid())] : [])).map { strdup($0) } + [nil]
        defer { args.forEach { free($0) } }
        var pid: pid_t = 0
        try check(posix_spawn(&pid,path,&actions,&attr,&args,environ))
        guard pid > 0 else { throw Failure("无效进程") }
        return pid
    }

    // Neither a leaked writer nor a noisy child can block cancellation or exit.
    private func readAvailable(_ fd: Int32) -> Data {
        var data = Data(), bytes = [UInt8](repeating:0,count:16384)
        for _ in 0..<16 {
            let count = Darwin.read(fd,&bytes,bytes.count)
            if count <= 0 { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return data
    }

    private func run(executable: URL, request: URL, emit: (String) -> Void) throws -> Exit {
        let output = Pipe(), errors = Pipe()
        let stdout = output.fileHandleForReading.fileDescriptor
        let stderr = errors.fileHandleForReading.fileDescriptor
        defer {
            try? output.fileHandleForReading.close()
            try? errors.fileHandleForReading.close()
        }
        for fd in [stdout,stderr] {
            guard fcntl(fd,F_SETFL,O_NONBLOCK) == 0 else { throw Failure("无法设置进度通道") }
        }
        let pid = try spawn(executable.path,request.path,out:output.fileHandleForWriting.fileDescriptor,
                            err:errors.fileHandleForWriting.fileDescriptor)
        try? output.fileHandleForWriting.close()
        try? errors.fileHandleForWriting.close()
        var pending = Data(), tail = Data()
        var discarding = false
        var status: Int32 = 0
        let clock = ContinuousClock()
        var activity = clock.now
        var term: ContinuousClock.Instant?
        var killed = false, timeout = false
        func drain() {
            let chunk = readAvailable(stdout)
            if !chunk.isEmpty { activity = clock.now }
            // An oversized line cannot smuggle a valid suffix in the next read.
            for byte in chunk {
                if byte == 10 {
                    if !discarding, !pending.isEmpty, let line = String(data:pending,encoding:.utf8) { emit(line) }
                    pending.removeAll(keepingCapacity:true)
                    discarding = false
                } else if !discarding {
                    if pending.count == 1024 { discarding = true }
                    else { pending.append(byte) }
                }
            }
            tail.append(readAvailable(stderr))
            if tail.count > 8192 { tail = Data(tail.suffix(8192)) }
        }
        while true {
            drain()
            let r = waitpid(pid,&status,WNOHANG)
            if r == pid { drain(); break }
            if r < 0 {
                if errno == EINTR { continue }
                return Exit(success:false,diagnostic:"无法确认子进程状态，保留临时目录",safeToClean:false)
            }
            // waitpid returned 0. Until we reap this child, its PID cannot be reused.
            let now = clock.now
            if let term {
                if !killed && now >= term + .seconds(2) {
                    kill(pid,SIGKILL)
                    killed = true
                }
                if now >= term + .seconds(5) {
                    let folder = request.deletingLastPathComponent()
                    // A stuck kernel operation must not pin a thread or the UI.
                    // Poll only this unreaped PID. No further signals are sent.
                    let watcher = DispatchSource.makeTimerSource(queue:.global(qos:.utility))
                    watcher.schedule(deadline:.now(),repeating:.seconds(1))
                    watcher.setEventHandler {
                        var code: Int32 = 0
                        let result = waitpid(pid,&code,WNOHANG)
                        if result == 0 || (result < 0 && errno == EINTR) { return }
                        watcher.cancel()
                        watcher.setEventHandler(handler:nil)
                        if result == pid { try? FileManager.default.removeItem(at:folder) }
                    }
                    watcher.resume()
                    return Exit(success:false,diagnostic:"系统暂未回收推理进程，已延后清理",safeToClean:false)
                }
            } else if stopping || now >= activity + idleLimit {
                timeout = !stopping
                term = now
                kill(pid,SIGTERM)
            }
            usleep(20_000)
        }
        let signal = status & 0x7f
        let code = signal == 0 ? "退出码 \(status >> 8)" : "信号 \(signal)"
        // Classify only. Never echo raw paths, prompt text or other stderr bytes.
        let text = String(decoding:tail,as:UTF8.self).lowercased()
        let hint: String
        if timeout { hint = "15 分钟无进度，已停止任务" }
        else if text.contains("out of memory") || text.contains("allocation failed") { hint = "内存分配失败，请关闭占用内存的应用" }
        else if text.contains("metallib") { hint = "Metal 资源加载失败，请重新构建" }
        else if text.contains("metal") { hint = "Metal 计算异常，请检查设备与可用内存" }
        else if text.contains("mlx") { hint = "MLX 计算异常，请检查模型与可用内存" }
        else { hint = "推理进程异常退出" }
        return Exit(success:status == 0 && !timeout,diagnostic:"\(hint)（\(code)）",safeToClean:true)
    }
}

// Permanent advisory lock files are never unlinked. Closing the owning
// descriptor (including process death) releases exactly that reservation.
final class LocalLock {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IndexTTSMac")
    static let runtime = root.appendingPathComponent("mcp-runtime")
    static func directory(_ url: URL) throws {
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var s = stat()
        guard lstat(url.path,&s)==0, s.st_uid==getuid(), s.st_mode & S_IFMT == S_IFDIR,
              url == root || s.st_mode & 0o077 == 0 else { throw Failure("本地任务目录不可用") }
    }
    let fd: Int32
    init?(_ name:String = "model") {
        do { try Self.directory(Self.root); try Self.directory(Self.runtime) } catch { return nil }
        let n = open(Self.runtime.appendingPathComponent(name+".lock").path,O_RDWR|O_CREAT|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK,0o600)
        var s = stat()
        guard n >= 0 else { return nil }
        guard fstat(n,&s)==0, s.st_uid==getuid(), s.st_mode & S_IFMT == S_IFREG, s.st_nlink==1,
              flock(n,LOCK_EX|LOCK_NB)==0 else { close(n); return nil }
        fd = n
    }
    deinit { close(fd) }
}
