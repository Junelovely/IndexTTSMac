import SwiftUI

@MainActor final class ModelSetup: ObservableObject {
    private let defaults: UserDefaults
    private let key = "IndexTTSMac.pendingModelFolder"
    private let resources: URL
    private var task: Task<Void,Never>?
    private var session = UUID()
    @Published var shown = false
    @Published var folder: URL
    @Published var progress: ModelProgress?
    @Published var message: String?
    @Published var paused = false
    @Published var active = false
    @Published var checking = false
    @Published var stopping = false
    private var started = false
    private var preflighting = false
    var preparing: Bool { active && !preflighting }

    init(defaults: UserDefaults = .standard, resources: URL = Bundle.main.resourceURL!) {
        self.defaults = defaults
        self.resources = resources
        let pending = Studio.embedded ? nil : defaults.url(forKey:key)
        self.folder = pending ?? Studio.standard
        self.paused = pending != nil
    }

    func startup(_ studio: Studio) {
        guard !started else { return }
        started = true
        guard !studio.busy, !studio.closing, studio.modelState == .pending else { return }
        if paused { shown = true; return }
        preflight(studio)
    }

    private func preflight(_ studio: Studio) {
        let id = UUID(), epoch = studio.modelEpoch, dir = studio.model, bundle = resources
        session = id
        active = true
        preflighting = true
        let check = Task.detached(priority:.userInitiated) {
            try ModelAudit.preflight(dir,resources:bundle)
        }
        task = Task {
            let result = await check.result
            guard session == id else { return }
            active = false
            preflighting = false
            task = nil
            guard !studio.closing, !studio.busy, studio.modelEpoch == epoch,
                  studio.model == dir, studio.modelState == .pending else { return }
            switch result {
            case .success:
                studio.acceptPreflight()
            case .failure(let error):
                message = message ?? (error as? Failure)?.message ?? "模型目录不可用，请检查连接或重新导入。"
                shown = true
            }
        }
    }

    // Explicit actions supersede any outstanding read on a disconnected volume.
    private func abandonPreflight() {
        guard preflighting else { return }
        session = UUID()
        task?.cancel()
        task = nil
        active = false
        preflighting = false
    }

    func selectFolder(forImport: Bool, studio: Studio) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = !forImport
        panel.prompt = forImport ? "导入并校验" : "保存到这里"
        panel.message = forImport ? "选择包含 11 个模型文件的目录。文件会保留在原处。" : "请为模型选择专用文件夹。支持外置磁盘。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if forImport { verify(url,studio:studio) }
        else { setFolder(url) }
    }

    func setFolder(_ url: URL) {
        folder = url
        paused = defaults.url(forKey:key) == url
        if !paused {
            let current = session
            Task {
                let exists = await Task.detached {
                    FileManager.default.fileExists(atPath:url.appendingPathComponent(".IndexTTSMac-Downloads").path)
                }.value
                if current == session && !preparing && folder == url && exists { paused = true }
            }
        }
        message = nil
        progress = nil
    }

    func verify(_ url: URL, studio: Studio) {
        guard !studio.busy, !preparing, !studio.closing, studio.transfers == 0, studio.recorder.active == nil else { return }
        let interrupted = preflighting
        abandonPreflight()
        session = UUID()
        let previous = studio.model, prior = studio.modelState
        active = true
        checking = true
        message = nil
        progress = nil
        studio.select(url)
        let epoch = studio.modelEpoch
        task = Task {
            while studio.busy && !studio.closing && studio.modelEpoch == epoch {
                try? await Task.sleep(for:.milliseconds(40))
            }
            active = false
            checking = false
            task = nil
            guard !studio.closing, studio.model == url, studio.modelEpoch == epoch else { return }
            if studio.checked && !studio.cancelled && !studio.engineBusy {
                defaults.removeObject(forKey:key)
                paused = false
                folder = url
                shown = false
            } else {
                shown = true
                message = studio.status
                if previous.standardizedFileURL.path != url.standardizedFileURL.path && (interrupted || prior != .pending) {
                    studio.restoreModel(previous,state:prior)
                    if interrupted { preflight(studio) }
                }
            }
        }
    }

    func download(_ studio: Studio) {
        guard !Studio.embedded else { return }
        abandonPreflight()
        guard !active, !studio.busy else { return }
        let id = UUID(), destination = folder
        session = id
        defaults.set(destination,forKey:key)
        message = nil
        paused = false
        active = true
        progress = ModelProgress(label:"正在检查文件和磁盘空间")
        task = Task {
            do {
                let plan = try ModelAsset.read(resources)
                try await ModelInstaller.install(plan,at:destination) { [controller = self] next in
                    Task { @MainActor in
                        guard controller.session == id, controller.active, !controller.checking, !controller.stopping else { return }
                        controller.progress = next
                    }
                }
                try Task.checkCancellation()
                active = false
                verify(destination,studio:studio)
            } catch {
                active = false
                paused = true
                stopping = false
                task = nil
                if !Task.isCancelled {
                    message = (error as? Failure)?.message ?? (error as? URLError)?.localizedDescription ?? "写入失败，请检查磁盘空间和目录权限。"
                }
            }
        }
    }

    func pause() {
        guard preparing, !checking else { return }
        stopping = true
        task?.cancel()
    }

    func dismiss() {
        if checking { return }
        if active { pause() }
        shown = false
    }

    func showLicense() {
        NSWorkspace.shared.open(resources.appendingPathComponent("Notices/IndexTTS-ZH.txt"))
    }
}

struct ModelSetupView: View {
    @ObservedObject var setup: ModelSetup
    @ObservedObject var studio: Studio
    private var downloading: Bool { setup.preparing && !setup.checking }
    private func amount(_ n: Int) -> String {
        n >= 1_000_000_000 ? String(format:"%.2f GB",Double(n)/1e9) : String(format:"%.1f MB",Double(n)/1e6)
    }
    private func rate(_ n: Double) -> String {
        n >= 1e6 ? String(format:"%.1f MB/s",n/1e6) : String(format:"%.0f KB/s",n/1000)
    }
    private func timeLeft(_ seconds: Double) -> String {
        if seconds > 3600 { return String(format:"约 %.1f 小时",seconds/3600) }
        if seconds > 60 { return "约 \(Int(ceil(seconds/60))) 分钟" }
        return "约 \(max(1,Int(seconds))) 秒"
    }
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack(spacing:14) {
                Image(systemName:"waveform").font(.system(size:26,weight:.semibold)).foregroundStyle(.white)
                    .frame(width:50,height:50)
                    .background(LinearGradient(colors:[.teal,Color.studio],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:14))
                VStack(alignment:.leading,spacing:5) {
                    Text(setup.checking ? "正在校验模型" : Studio.embedded ? "检查内置模型" : downloading ? "正在准备语音模型" : setup.paused ? "继续准备语音模型" : "欢迎使用 IndexTTSMac")
                        .font(.system(size:21,weight:.semibold))
                    Text(Studio.embedded ? "可重新校验内置模型，或临时选择外部模型。" : "在 Mac 上合成语音，准备完成后即可离线使用。").foregroundStyle(.secondary)
                }
            }
            VStack(alignment:.leading,spacing:15) {
                HStack {
                    Text("IndexTTS 2.0").font(.headline)
                    Text("FP32").font(.caption.bold()).foregroundStyle(Color.studio).padding(.horizontal,7).padding(.vertical,3)
                        .background(Color.studio.opacity(0.1),in:Capsule())
                    Spacer()
                    Text("模型 6.09 GB").foregroundStyle(.secondary)
                }
                Divider()
                if setup.checking {
                    HStack { ProgressView().controlSize(.small); Text(studio.status).lineLimit(1) }
                } else if let p = setup.progress, downloading || setup.paused {
                    HStack {
                        Text(setup.stopping ? "正在保存进度…" : setup.paused ? "已保留下载进度" : p.label).lineLimit(1)
                        Spacer()
                        if p.total > 0 { Text("\(Int(Double(p.received)*100/Double(p.total)))%").bold() }
                    }
                    if p.total > 0 {
                        ProgressView(value:Double(p.received),total:Double(p.total)).tint(Color.studio)
                        HStack {
                            Text(amount(p.received)+" / "+amount(p.total))
                            Spacer()
                            if p.rate > 0 && downloading {
                                Text(rate(p.rate))
                                if p.received < p.total { Text(timeLeft(Double(p.total-p.received)/p.rate)) }
                            }
                        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else if downloading { ProgressView().controlSize(.small) }
                } else if Studio.embedded {
                    Text("若内置文件损坏，请重新构建一体版。").note()
                } else {
                    Text("将自动下载并校验模型文件。下载期间请预留 8 GB 可用空间。").note()
                }
                if !Studio.embedded && !setup.checking {
                    HStack {
                        Image(systemName:"externaldrive").foregroundStyle(.secondary)
                        Text(setup.folder == Studio.standard ? "保存位置 · 默认模型目录" : (setup.folder.path as NSString).abbreviatingWithTildeInPath)
                            .truncationMode(.middle).lineLimit(1).help(setup.folder.path).font(.callout)
                        Spacer()
                        if !setup.preparing {
                            Button("更改…") { setup.selectFolder(forImport:false,studio:studio) }.controlSize(.small)
                            if setup.folder != Studio.standard {
                                Button("默认") { setup.setFolder(Studio.standard) }.controlSize(.small)
                            }
                        }
                    }
                }
            }.panel(18)
            if let issue = setup.message {
                Label(issue,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            if setup.preparing {
                HStack {
                    Text(setup.checking ? "已完成的文件会保留在本机。" : "暂停或退出后，可从上次的位置继续。").note()
                    Spacer()
                    if setup.checking { Button("停止校验") { studio.cancel() } }
                    else {
                        Button("取消") { setup.dismiss() }
                        Button("暂停") { setup.pause() }.disabled(setup.stopping).buttonStyle(.borderedProminent)
                    }
                }
            } else {
                HStack(spacing:4) {
                    Text("模型来自 Hugging Face，下载或使用前请阅读")
                    Button("模型许可") { setup.showLicense() }.buttonStyle(.link)
                }.font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("稍后") { setup.dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("导入已有模型…") { setup.selectFolder(forImport:true,studio:studio) }
                    if Studio.embedded {
                        Button("校验内置模型") { setup.verify(Studio.standard,studio:studio) }
                    } else {
                        Button { setup.download(studio) } label: {
                            Label(setup.paused ? "继续下载" : "立即下载",systemImage:"arrow.down.circle.fill")
                                .font(.system(size:13,weight:.semibold)).foregroundStyle(.white)
                                .padding(.horizontal,16).frame(height:34)
                                .background(Color(red:0,green:0.45,blue:0.40),in:Capsule())
                        }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
                    }
                }.controlSize(.large)
            }
        }.padding(26).frame(width:530).background(Color.workspace).tint(Color.studio)
    }
}
