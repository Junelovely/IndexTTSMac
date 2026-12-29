import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct LibraryNotice: Equatable {
    let message: String
    let error: Bool
}

@MainActor final class Studio: ObservableObject {
    static let standard = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IndexTTSMac/Models/standard")
    @Published var model: URL
    @Published var voice: URL?
    @Published var reference: URL?
    @Published var mode = 0 {
        didSet {
            if let issue = requiredReferenceIssue { note(issue) }
        }
    }
    @Published var strength: Float = 1
    @Published var levels = Array(repeating: Float.zero, count: 8)
    @Published var script = ""
    @Published var gap = 220
    @Published private var activity = "准备就绪"
    @Published private var operationFailed = false
    @Published var libraryNotice: LibraryNotice?
    // Derive the alert from the currently required lanes. A late successful
    // decoder must never clear the other lane's unresolved error.
    var requiredReferenceIssue: String? {
        if let error = issues[.voice] { return "参考音色 · " + error }
        if mode == 1, let error = issues[.emotion] { return "情绪参考 · " + error }
        return nil
    }
    var status: String {
        get {
            if !busy && !operationFailed, let issue = requiredReferenceIssue { return issue }
            return activity
        }
        set { activity = newValue; note(newValue) }
    }
    var failed: Bool {
        get { operationFailed || (!busy && requiredReferenceIssue != nil) }
        set { operationFailed = newValue }
    }
    func note(_ message: String) {
        guard !message.isEmpty, diagnostics.last != message else { return }
        diagnostics.append(message)
        if diagnostics.count > 80 { diagnostics.removeFirst() }
    }
    func markIssue(_ lane: Lane, _ message: String) {
        issues[lane] = message
        if lane == .voice || lane == .emotion {
            guard let issue = requiredReferenceIssue else { return }
            if !busy && !operationFailed { activity = "准备就绪" }
            note(issue)
        } else { fail(message) }
    }
    @Published var diagnostics = [String]()
    @Published var clips = [Lane:Clip]()
    @Published var loading = Set<Lane>()
    @Published var issues = [Lane:String]()
    @Published var settings = Parameters()
    @Published var randomEmotion = false
    @Published var seedText = ""
    @Published var autoHistory: Bool { didSet { defaults.set(autoHistory,forKey:"keepHistory") } }
    @Published var history = [Entry]()
    @Published var voices = [Entry]()
    @Published var samples = [Sample]()
    @Published var drawer: Drawer?
    @Published var saving = false
    @Published var progress: Double?
    @Published var currentLane: Lane = .result
    @Published var playingLane: Lane?
    @Published var playingTime: Double = 0
    let recorder = Recorder()
    let vault: Vault
    var loads = [Lane:Task<Void,Never>]()
    var playTask: Task<Void,Never>?
    var playbackID = UUID()
    var playStart: Double = 0
    var playEnd: Double = 0
    var pinned: URL?
    var privateSources = Set<URL>()
    var generationIssue: String? {
        if let issue = inputIssue { return issue }
        if !checked { return "请先校验模型" }
        if let issue = requiredReferenceIssue { return issue }
        if voice == nil || loading.contains(.voice) { return "请先选择参考音色" }
        if mode == 1 {
            if reference == nil || loading.contains(.emotion) { return "请选择情绪参考音频" }
        }
        if !seedText.isEmpty && UInt64(seedText) == nil { return "种子需为非负整数" }
        if !settings.valid { return "请检查高级参数" }
        return nil
    }
    @Published var busy = false
    @Published private(set) var modelState = ModelState.pending
    var checked: Bool { modelState == .valid }
    var inputIssue: String? { Script.issue(script) }
    @Published var output: URL?
    @Published var playing: URL?
    var player: AVAudioPlayer?
    private let executable: URL
    private let defaults: UserDefaults
    private var worker: Worker?
    var closing = false
    private var onClosed: (() -> Void)?
    private var part = ""
    private var reportedFailure: String?

    init(executable: URL = Bundle.main.executableURL!, defaults: UserDefaults = .standard, vault: Vault = Vault()) {
        self.vault = vault
        self.autoHistory = defaults.bool(forKey:"keepHistory")
        self.executable = executable
        self.defaults = defaults
        self.model = defaults.url(forKey:"model") ?? Self.standard
    }
    private var cancelled = false
    private(set) var work: URL?

    func choose(folder: Bool = false, emotion: Bool = false) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = folder
        panel.canChooseFiles = !folder
        panel.allowsMultipleSelection = false
        panel.prompt = folder ? "选择并校验" : "使用音频"
        if !folder { panel.allowedContentTypes = [.audio] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if folder { select(url) }
        else { load(url,into:emotion ? .emotion : .voice) }
    }

    func select(_ dir: URL) {
        guard !busy else { return }
        model = dir
        modelState = .pending
        start(checkOnly: true)
    }

    func fail(_ reason: String) {
        failed = true
        status = reason
    }

    func start(checkOnly: Bool = false) {
        guard !busy, !closing, recorder.active == nil else { return }
        if !checkOnly {
            if !seedText.isEmpty && UInt64(seedText) == nil { fail("种子应为非负整数"); return }
            for lane in ([Lane.voice] + (mode == 1 ? [.emotion] : [])) {
                if let clip = clips[lane], !clip.current { invalidate(lane); return }
                if let issue = requiredReferenceIssue { failed = false; note(issue); return }
            }
            if let issue = inputIssue { fail(issue); return }
            guard voice != nil else { fail("请先选择参考音色"); return }
            guard mode != 1 || reference != nil else { fail("请选择情绪参考音频"); return }
        }
        stop()
        cancelled = false
        failed = false
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = temp.appendingPathComponent("job.json")
        let result = temp.appendingPathComponent("配音.wav")
        let job = checkOnly ? Job(model:model) : snapshot(result)
        let persist = autoHistory && !checkOnly
        let capturedPrivateSources = privateSources
        let reuseValidationOnCancel = !checkOnly && checked && model == job.model
        progress = nil
        diagnostics.removeAll()
        do {
            try job.validate()
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(job).write(to: request, options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            fail((error as? Failure)?.message ?? "无法创建临时任务，请检查可用空间")
            return
        }
        let child = Worker()
        worker = child
        work = temp
        busy = true
        reportedFailure = nil
        part = ""
        status = "准备中…"
        if checkOnly { modelState = .pending }
        child.start(executable:executable, request:request) { [self] line in
            guard worker === child else { return }
            switch line {
            case Stage.verifying:
                try? FileManager.default.removeItem(at:request)
                modelState = .checking
            case Stage.verified:
                if modelState != .invalid { modelState = .valid }
            case Stage.failed: modelState = .invalid
            default:
                guard !cancelled else { return }
                if line.hasPrefix("失败 · ") { reportedFailure = line }
                if line.hasPrefix("第 ") {
                    part = String(line.prefix(while: { $0 != "·" }))
                    let words = line.split(separator:" ")
                    if words.count >= 4, let current = Double(words[1]), let total = Double(words[3]) {
                        progress = (current-1)/max(1,total)
                    }
                }
                if line.hasPrefix("扩散 ") {
                    let words = part.split(separator:" ")
                    if words.count >= 4, let current = Double(words[1]), let total = Double(words[3]),
                       let word = line.split(separator:" ").dropFirst().first, let step = Double(word) {
                        progress = (current-1+0.5+step/50)/max(1,total)
                    }
                }
                status = (line.hasPrefix("扩散") ? part : "") + line
            }
        } completion: { [self] exit in
            guard worker === child else { return }
            worker = nil
            work = nil
            progress = nil
            busy = false
            if cancelled && modelState != .invalid {
                if checkOnly { modelState = .pending }
                else if modelState == .checking {
                    modelState = reuseValidationOnCancel && job.model == model && exit.safeToClean ? .valid : .pending
                }
            } else if modelState == .checking { modelState = .invalid }
            if !exit.safeToClean { fail(exit.diagnostic) }
            else if cancelled {
                if modelState == .invalid { fail("模型校验失败，请重新校验") }
                else { status = "已取消" }
            }
            else if exit.success && checked && (checkOnly || FileManager.default.fileExists(atPath:result.path)) {
                defaults.set(model,forKey:"model")
                if !checkOnly {
                    stop()
                    removeOutput()
                    output = result
                    currentLane = .result
                    load(result,into:.result)
                    if persist {
                        busy = true
                        saving = true
                        Task {
                            do {
                                _ = try await vault.saveResult(job,privateSources:capturedPrivateSources)
                                history = try await vault.list(.history)
                                status += " · 已存入历史"
                                checkLinks()
                            } catch { fail("未能保存历史，请立即导出当前成品") }
                            saving = false
                            busy = false
                            if closing { finishClose() }
                        }
                    } else { checkLinks() }
                    return
                }
            } else {
                if !checkOnly { checkLinks() }
                if let issue = requiredReferenceIssue, !checkOnly, checked {
                    failed = false
                    note(issue)
                } else { fail(reportedFailure ?? exit.diagnostic) }
            }
            if exit.safeToClean { try? FileManager.default.removeItem(at:temp) }
            if closing { finishClose() }
        }
    }

    // Serialise file publication with worker replacement and app termination.
    func beginSave(_ message: String) -> Bool {
        guard !busy, !closing else { return false }
        busy = true
        saving = true
        status = message
        return true
    }

    func endSave() {
        saving = false
        busy = false
        if closing { finishClose() }
    }

    func cancel() {
        guard let worker else { return }
        cancelled = true
        status = "正在停止…"
        worker.cancel()
    }

    func removeOutput() {
        if let output { try? FileManager.default.removeItem(at: output.deletingLastPathComponent()) }
        output = nil
    }

    func close(completion: @escaping () -> Void) {
        closing = true
        onClosed = completion
        stop()
        recorder.cancel()
        if busy { cancel() } else { finishClose() }
    }

    func finishClose() {
        for task in loads.values { task.cancel() }
        recorder.close()
        if let pinned { try? FileManager.default.removeItem(at:pinned) }
        removeOutput()
        onClosed?()
        onClosed = nil
    }
}
