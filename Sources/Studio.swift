import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

struct LibraryNotice: Equatable {
    let message: String
    let error: Bool
}

@MainActor final class Studio: ObservableObject {
    static let embedded = Bundle.main.bundleIdentifier == "local.indexttsmac.studio.embedded"
    static let standard = embedded
        ? Bundle.main.resourceURL!.appendingPathComponent("Models/standard", isDirectory:true)
        : FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/IndexTTSMac/Models/standard")
    @Published var model: URL {
        didSet {
            if oldValue != model {
                modelEpoch = UUID()
                modelState = .pending
            }
        }
    }
    private(set) var modelEpoch = UUID()
    @Published var voice: URL?
    @Published var reference: URL?
    @Published var mode = 0 {
        didSet {
            if mode != oldValue { resetSeriesFeedback() }
            if let issue = requiredReferenceIssue { note(issue) }
        }
    }
    @Published var strength: Float = 1
    @Published var levels = Array(repeating: Float.zero, count: 8)
    @Published var script = "" {
        didSet { if script != oldValue { resetSeriesFeedback() } }
    }
    @Published var gap = 220
    @Published private var activity = "准备就绪"
    @Published private var operationFailed = false
    @Published var libraryNotice: LibraryNotice?
    // Derive the alert from the currently required lanes. A late successful
    // decoder must never clear the other lane's unresolved error.
    var requiredReferenceIssue: String? { referenceIssue(variants:false) }
    private func referenceIssue(variants: Bool) -> String? {
        if let error = issues[.voice] { return "参考音色 · " + error }
        if !variants, mode == 1, let error = issues[.emotion] { return "情绪参考 · " + error }
        return nil
    }
    // The worker's latest outcome belongs to the request, not to whichever
    // tab happens to be open. The editor still validates its own two inputs.
    @Published private(set) var variantActivity = false
    // Editing invalidates only the last independent run's feedback. Later
    // errors (e.g. saving history) and lane-specific issues keep their owner.
    private var seriesOutcome = false
    func resetSeriesFeedback() {
        guard !busy, variantActivity || dialogueActivity else { return }
        variantActivity = false
        dialogueActivity = false
        guard seriesOutcome else { return }
        seriesOutcome = false
        operationFailed = false
        activity = "准备就绪"
    }
    var status: String {
        get {
            if !busy && !operationFailed, let issue = referenceIssue(variants:variantActivity) { return issue }
            return activity
        }
        set { seriesOutcome = false; activity = newValue; note(newValue) }
    }
    var failed: Bool {
        get { operationFailed || (!busy && referenceIssue(variants:variantActivity) != nil) }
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
            guard let issue = referenceIssue(variants:variantActivity) else { return }
            if !busy && !operationFailed { activity = "准备就绪" }
            note(issue)
        } else { fail(message) }
    }
    @Published var diagnostics = [String]()
    @Published var clips = [Lane:Clip]()
    @Published var loading = Set<Lane>()
    @Published var issues = [Lane:String]()
    @Published var chosen: Set<Mood> = [.natural,.warm]
    @Published var randomVersions = false
    @Published var seriesRun: SeriesRun?
    @Published private(set) var dialogueActivity = false
    @Published var dialogueText = ""
    @Published var inlineRun: SeriesRun?
    @Published var listenIndex = 0
    @Published var following: Int?
    @Published var inlineNotice = ""
    var followMuted = false
    @Published var gapTask: Task<Void,Never>?
    @Published var playbackIssue: String?
    @Published var seriesNotice = ""
    @Published var transfers = 0
    var playingShelf: Shelf?
    @Published var profiling = false
    @Published var settings = Parameters()
    @Published var randomEmotion = false
    @Published var seedText = ""
    @Published var autoHistory: Bool { didSet { defaults.set(autoHistory,forKey:"keepHistory") } }
    @Published var history = [Entry]()
    @Published var voices = [Entry]()
    @Published var samples = [Sample]()
    @Published var drawer: Drawer? {
        didSet { if oldValue != drawer && (following != nil || preparingPlayback) { stop() } }
    }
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
    var generationIssue: String? { inputProblem(variants:false) }
    func inputProblem(variants: Bool, dialogue: Bool = false) -> String? {
        if !dialogue, let issue = inputIssue { return issue }
        if variants {
            if script.count > SeriesRequest.shortLimit { return "多情绪试听最多 120 字，请精简或切换到分段试听" }
            // Only definite line breaks here. The model still validates the
            // actual token count and one-segment constraint in the worker.
            var spoken = false
            for line in script.split(whereSeparator: \.isNewline) where Script.issue(String(line)) == nil {
                if spoken { return "多情绪试听限一个分段，请合并朗读行或切换到分段试听" }
                spoken = true
            }
        }
        if !canSubmit { return modelState == .invalid && operationFailed ? activity : "请先校验模型" }
        if let issue = issues[.voice] { return issue }
        if voice == nil || loading.contains(.voice) { return "请先选择参考音色" }
        if mode == 1 && !variants {
            if let issue = requiredReferenceIssue { return issue }
            if reference == nil || loading.contains(.emotion) { return "请选择情绪参考音频" }
        }
        if !seedText.isEmpty && UInt64(seedText) == nil { return "种子需为非负整数" }
        if !settings.valid { return "请检查高级参数" }
        return nil
    }
    struct Feedback {
        let message: String
        let error: Bool
        let disabled: Bool
    }

    var editorFeedback: Feedback {
        let issue = busy ? nil : generationIssue
        if (variantActivity || dialogueActivity), let issue {
            let channel = requiredReferenceIssue
            return Feedback(message:channel ?? issue,error:channel != nil || modelState == .invalid,disabled:true)
        }
        return Feedback(message:busy || failed ? status : issue ?? status,error:failed,disabled:busy || issue != nil)
    }

    func seriesFeedback(variants: Bool) -> Feedback {
        if busy { return Feedback(message:activity,error:operationFailed,disabled:true) }
        if let issue = inputProblem(variants:variants) {
            return Feedback(message:issue,error:true,disabled:true)
        }
        if variants && chosen.count < 2 {
            return Feedback(message:"请至少选择两种情绪",error:true,disabled:true)
        }
        if transfers > 0 { return Feedback(message:"正在保存试听音频…",error:false,disabled:true) }
        guard !dialogueActivity, variants == variantActivity else { return Feedback(message:"准备就绪",error:false,disabled:false) }
        return Feedback(message:activity,error:operationFailed,disabled:false)
    }
    @Published var busy = false
    @Published private(set) var modelState = ModelState.pending
    var checked: Bool { modelState == .valid }
    var canSubmit: Bool { checked || modelState == .ready }

    func acceptPreflight() {
        guard modelState == .pending, !busy, !closing else { return }
        modelState = .ready
        status = "预检通过，生成前将完整校验"
    }

    // Only restore the untouched prior selection after a different import failed.
    func restoreModel(_ url: URL,state: ModelState) {
        guard !busy, !closing, model != url else { return }
        model = url
        modelState = state
        failed = state == .invalid
        status = state.rawValue
    }
    var inputIssue: String? { Script.issue(script) }
    @Published var output: URL?
    @Published var playing: URL?
    var player: AVAudioPlayer?
    var preparingPlayback: Bool { playing != nil && player == nil }
    private let executable: URL
    private let defaults: UserDefaults
    private var worker: Worker?
    var closing = false
    private var onClosed: (() -> Void)?
    private var part = ""
    private var reportedFailure: String?
    private(set) var engineBusy = false

    init(executable: URL = Bundle.main.executableURL!, defaults: UserDefaults = .standard, vault: Vault = Vault()) {
        self.vault = vault
        self.autoHistory = defaults.bool(forKey:"keepHistory")
        self.executable = executable
        self.defaults = defaults
        self.model = Self.embedded ? Self.standard : (defaults.url(forKey:"model") ?? Self.standard)
    }
    var joining: Task<Void,Never>?
    var cancelled = false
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
        guard !busy, transfers == 0 else { return }
        model = dir
        start(checkOnly: true)
    }

    func fail(_ reason: String) {
        failed = true
        status = reason
    }

    func start(checkOnly: Bool = false, series: SeriesRequest? = nil, original: SeriesRun? = nil) {
        guard !busy, !closing, transfers == 0, recorder.active == nil else { return }
        variantActivity = series?.variants == true
        dialogueActivity = series?.dialogue != nil
        engineBusy = LocalLock() == nil
        if engineBusy { fail("引擎正忙，请稍后重试"); return }
        if !checkOnly && original == nil {
            if !seedText.isEmpty && UInt64(seedText) == nil { fail("种子应为非负整数"); return }
            let checkEmotion = mode == 1 && series?.variants != true
            for lane in ([Lane.voice] + (checkEmotion ? [.emotion] : [])) {
                if let clip = clips[lane], !clip.current { invalidate(lane); return }
                if let issue = issues[lane] { failed = false; note(issue); return }
            }
            if series?.dialogue == nil, let issue = inputIssue { fail(issue); return }
            guard voice != nil else { fail("请先选择参考音色"); return }
            guard !checkEmotion || reference != nil else { fail("请选择情绪参考音频"); return }
        }
        if preparingPlayback || (original == nil && playingShelf == nil) { stop() }
        cancelled = false
        failed = false
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let request = temp.appendingPathComponent("job.json")
        let result = temp.appendingPathComponent("配音.wav")
        var snapshotJob = checkOnly ? Job(model:model,profile:profiling) : snapshot(result)
        if let original {
            snapshotJob = original.source
            snapshotJob.output = result
            snapshotJob.profile = profiling
        }
        snapshotJob.series = series ?? (checkOnly ? nil : SeriesRequest(moods:[],inline:true))
        if let first = series?.dialogue?.first { snapshotJob.script = first }
        if series?.variants == true {
            snapshotJob.reference = nil
            snapshotJob.emotionStamp = nil
            snapshotJob.emotionSpan = nil
        }
        let job = snapshotJob
        let run: SeriesRun?
        let persist = autoHistory && !checkOnly
        let capturedPrivateSources = privateSources
        let priorState = modelState
        modelEpoch = UUID()
        progress = nil
        diagnostics.removeAll()
        do {
            try job.validate()
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(job).write(to: request, options: .atomic)
            run = try job.series == nil ? nil : SeriesRun(job,work:temp,persist:persist)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            fail((error as? Failure)?.message ?? "无法创建临时任务，请检查可用空间")
            return
        }
        if following != nil || (playingShelf != nil && playingShelf === inlineRun?.shelf) { stop() }
        inlineRun = nil
        inlineNotice = ""
        listenIndex = 0
        if let run {
            if run.request.inline == true { inlineRun = run }
            else if let original, let target = run.request.replacement {
                run.parts = original.parts
                run.next = target.index
                original.redoIndex = target.index
            } else { seriesRun = run }
            seriesNotice = ""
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
            case "@busy": engineBusy = true
            case Stage.verifying:
                try? FileManager.default.removeItem(at:request)
                modelState = .checking
            case Stage.verified:
                if modelState != .invalid { modelState = .valid }
            case Stage.failed: modelState = .invalid
            default:
                if line.hasPrefix("@") {
                    if let run, inlineRun === run || seriesRun === (original ?? run) {
                        run.receive(line)
                        if inlineRun === run && !cancelled { advanceIfReady(run) }
                        if run.protocolError { child.cancel() }
                        objectWillChange.send()
                    }
                    return
                }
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
                if line.hasPrefix("诊断 ") { note(line); return }
                if let run, let i = run.current, run.request.independent {
                    let local = line.hasPrefix("扩散 ") ? (progress ?? 0) : 0
                    progress = max(Double(i)/Double(run.count),(Double(i)+local)/Double(run.count))
                    status = run.title(i) + " · " + line
                } else { status = (line.hasPrefix("扩散") ? part : "") + line }
            }
        } completion: { [self] exit in
            guard worker === child else { return }
            if let run, let i = run.current, !cancelled { run.errors[i] = "生成失败" }
            run?.ended = true
            if let run, inlineRun === run {
                if run.count == 0 { inlineRun = nil }
                else if cancelled || !exit.success || !run.complete {
                    if following != nil { stop() }
                    inlineNotice = cancelled ? "已取消 · 保留已就绪分段" : "未完成 · 可试听已就绪分段"
                }
            }
            run?.current = nil
            worker = nil
            work = nil
            progress = nil
            busy = false
            if engineBusy {
                modelState = priorState
                original?.redoIndex = nil
                fail("引擎正忙，请稍后重试")
                if exit.safeToClean { try? FileManager.default.removeItem(at:temp) }
                if closing { finishClose() }
                return
            }
            if cancelled && modelState != .invalid {
                if priorState == .invalid { modelState = .invalid }
                else if job.model != model || !exit.safeToClean { modelState = .pending }
                else if priorState == .ready { modelState = .ready }
                else if checkOnly { modelState = .pending }
                else if modelState == .checking { modelState = priorState == .valid ? .valid : .pending }
            } else if modelState == .checking { modelState = .invalid }
            if let original, let run {
                original.redoIndex = nil
                if exit.success && !cancelled && checked && exit.safeToClean, let redo = run.request.replacement,
                   let take = run.takes[redo.index], seriesRun === original {
                    rejoin(original,index:redo.index,replacement:take,folder:temp,result:result,persist:persist)
                    return
                }
                seriesNotice = "重做未提交，保留原段和成品"
            }
            if checkOnly && !exit.success && !cancelled { modelState = .invalid }
            if !exit.safeToClean { fail(exit.diagnostic) }
            else if cancelled {
                if modelState == .invalid { fail("模型校验失败，请重新校验") }
                else { status = "已取消" }
            }
            else if run?.protocolError == true { fail("台词结果验证失败，已停止并保留有效条目") }
            else if exit.success, checked, let run, run.request.dialogue != nil {
                checkLinks()
                if run.next != run.count || run.takes.isEmpty { fail("台词结果不完整，保留已就绪条目") }
                else {
                    status = "台词完成 · \(run.takes.count) / \(run.count) 条可用"
                    failed = !run.errors.isEmpty
                }
            }
            else if exit.success, checked, let run, run.request.variants {
                if run.takes.isEmpty { fail("没有可用版本") }
                else { status = "已生成 \(run.takes.count) / \(run.count) 个版本，打开多版本试听" }
            }
            else if exit.success && run != nil && !(run?.request.inline == true && run?.count == 0) && (run?.complete != true || (try? WaveJoin.frames(result)) == nil) {
                fail("分段未全部就绪，保留原成品")
            }
            else if exit.success && checked && (checkOnly || FileManager.default.fileExists(atPath:result.path)) {
                if !Self.embedded { defaults.set(model,forKey:"model") }
                if !checkOnly {
                    replaceResult(result)
                    if persist {
                        var record = job
                        record.series = nil
                        if let run, run.count > 0 { record.segmentSeeds = (0..<run.count).compactMap { run.takes[$0]?.seed } }
                        busy = true
                        saving = true
                        Task {
                            do {
                                _ = try await vault.saveResult(record,privateSources:capturedPrivateSources)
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
                if let issue = referenceIssue(variants:job.series?.variants == true), !checkOnly, checked {
                    failed = false
                    note(issue)
                } else { fail(reportedFailure ?? exit.diagnostic) }
            }
            if let run, run.request.independent, exit.safeToClean, modelState != .invalid {
                seriesOutcome = true
                if run.request.dialogue != nil {
                    run.dialogueOutcome = LibraryNotice(message:activity,error:operationFailed)
                }
            }
            if exit.safeToClean { try? FileManager.default.removeItem(at:temp) }
            if closing { finishClose() }
        }
    }

    // Serialise file publication with worker replacement and app termination.
    func beginSave(_ message: String) -> Bool {
        guard !busy, !closing, transfers == 0 else { return false }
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
        if following != nil || preparingPlayback { stop() }
        if let joining {
            cancelled = true
            joining.cancel()
            status = "正在取消拼接…"
            return
        }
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
        guard !busy, transfers == 0 else { return }
        seriesRun = nil
        inlineRun = nil
        for task in loads.values { task.cancel() }
        recorder.close()
        if let pinned { try? FileManager.default.removeItem(at:pinned) }
        removeOutput()
        onClosed?()
        onClosed = nil
    }
}
