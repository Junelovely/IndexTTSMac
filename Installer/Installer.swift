import SwiftUI
import AppKit

private let accent = Color(red:0.008,green:0.45,blue:0.41)
private let upstream = URL(string:"https://github.com/chenlu-hung/indextts2-mlx/tree/a1cd1cd7c52e0930e7cf5c55f4fe910167e2c51e")!
private let docs = URL(string:"https://github.com/Junelovely/IndexTTSMac/tree/v2.1.0")!

@MainActor final class Wizard: ObservableObject {
    @Published var edition = "Lite"
    @Published var online = false
    @Published var permitted = false
    @Published var archive: URL?
    @Published var folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
    @Published var models = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/IndexTTSMac/Models/standard")
    @Published var status = ""
    @Published var checked = false
    @Published var ready = false
    @Published var running = false
    @Published var stopped = false
    @Published var progress = 0.0
    @Published var problem = ""
    @Published var installed: URL?
    private var child: Process?
    private var onEnd: (() -> Void)?
    var target: URL { folder.appendingPathComponent("IndexTTSMac "+edition+".app") }
    var canStart: Bool { ready && permitted && (online || archive != nil) && !running }

    func check() {
        guard !running else { return }
        checked = false
        ready = false
        status = "正在检查本机环境…"
        problem = ""
        Task {
            let message = await Task.detached { () -> String in
                func ok(_ tool:String, _ args: [String]) -> Bool {
                    let p=Process()
                    p.executableURL=URL(fileURLWithPath:tool)
                    p.arguments=args
                    p.standardOutput=FileHandle.nullDevice
                    p.standardError=FileHandle.nullDevice
                    do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
                }
                if !ok("/usr/bin/xcode-select",["-p"]) || !ok("/usr/bin/xcodebuild",["-version"]) {
                    return "请先安装并打开完整 Xcode，在设置中选择命令行工具。"
                }
                if !ok("/usr/bin/xcrun",["metal","--version"]) { return "请先在 Xcode 的组件设置中安装 Metal Toolchain。" }
                if !ok("/usr/bin/python3",["-I","-B","-c","import sys;sys.exit(sys.version_info < (3,9))"]) {
                    return "请检查 Xcode 自带的 Python 3.9 或更新版本。"
                }
                return ""
            }.value
            ready = message.isEmpty
            status = ready ? "Xcode、Metal 和 Python 3 已就绪" : message
            checked = true
        }
    }

    func choose(_ kind:String) {
        let p=NSOpenPanel()
        p.canChooseDirectories = kind != "archive"
        p.canChooseFiles = !p.canChooseDirectories
        p.canCreateDirectories = kind == "folder"
        p.allowsMultipleSelection = false
        p.message = kind == "archive" ? "选择已获授权的 a1cd1cd7 版本源码包（tar.gz）" : kind == "models" ? "选择包含 11 个模型文件的目录" : "选择保存应用的位置"
        guard p.runModal() == .OK, let url=p.url else { return }
        if kind == "archive" { archive = url }
        else if kind == "models" { models = url }
        else { folder = url }
        problem = ""
    }

    func start() {
        guard canStart, let script=Bundle.main.url(forResource:"install",withExtension:"py") else {return}
        let out=target
        if FileManager.default.fileExists(atPath:out.path) { problem="该位置已有同名应用。请移走旧版或更改安装位置。"; return }
        var args=["-I","-B",script.path,edition,"--destination",folder.path,"--authorized"]
        if online { args.append("--upstream") }
        else if let archive { args += ["--engine",archive.path] }
        else { return }
        if edition == "Full" { args += ["--model",models.path] }
        let process=Process(), pipe=Pipe()
        process.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        process.arguments=args
        process.standardOutput=pipe
        process.standardError=FileHandle.nullDevice
        process.standardInput=FileHandle.nullDevice
        process.currentDirectoryURL=FileManager.default.homeDirectoryForCurrentUser
        problem = ""
        progress = 0
        status="正在启动安装程序…"
        stopped=false
        do { try process.run() } catch { problem="无法启动 Xcode 的 Python 工具。";check();return }
        child=process
        running=true
        Task {
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    let fields=line.split(separator:"|",maxSplits:1)
                    guard fields.count==2, let step=Double(fields[0]) else {continue}
                    if step >= 0 { progress=step/100; status=String(fields[1]) }
                    else { problem=String(fields[1]) }
                }
            } catch { problem="未能读取安装进度。" }
            await Task.detached { process.waitUntilExit() }.value
            if process.terminationStatus==0 && FileManager.default.fileExists(atPath:out.path) {
                installed = out
            } else if stopped { problem="安装已取消，原有应用未改动。" }
            else if problem.isEmpty { problem="安装未完成，请查看安装日志。" }
            status="Xcode、Metal 和 Python 3 已就绪"
            running=false
            child=nil
            onEnd?()
            onEnd=nil
        }
    }

    func cancel(whenDone:(()->Void)?=nil) {
        if let whenDone { onEnd=whenDone }
        if !stopped, let child, child.isRunning, progress < 0.98 { stopped=true; child.terminate() }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    weak var wizard: Wizard?
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard let wizard, wizard.running else {return .terminateNow}
        wizard.cancel { sender.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}

struct SetupPage: View {
    @ObservedObject var app:Wizard
    func pathRow(_ label:String,_ value:String,_ key:String) -> some View {
        HStack(spacing:12) {
            Text(label).foregroundStyle(.secondary).frame(width:62,alignment:.leading)
            Text(value).lineLimit(1).truncationMode(.middle).help(value)
            Spacer()
            Button("选择…") { app.choose(key) }.controlSize(.small)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:19) {
            HStack(spacing:14) {
                Image(systemName:"waveform").font(.system(size:26,weight:.semibold)).foregroundStyle(.white)
                    .frame(width:52,height:52).background(LinearGradient(colors:[.teal,accent],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:14))
                VStack(alignment:.leading,spacing:4) {
                    Text("IndexTTSMac 安装器").font(.system(size:22,weight:.bold))
                    Text("本机编译  ·  Apple Silicon  ·  macOS 14+").foregroundStyle(.secondary)
                }
                Spacer()
                Link("项目主页",destination:docs)
            }
            if let file=app.installed {
                Label("已安装 IndexTTSMac "+app.edition,systemImage:"checkmark.circle.fill").font(.title3.bold()).foregroundStyle(accent)
                Text(app.edition=="Lite" ? "打开应用后可以下载或导入已有的语音模型。" : "模型已随应用安装，可以离线使用。")
                HStack {
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                    Spacer()
                    Button("打开应用") { NSWorkspace.shared.open(file) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            } else if app.running {
                Text(app.stopped ? "正在停止并清理临时文件…" : app.status).font(.headline)
                ProgressView(value:app.progress)
                HStack {
                    Text("请保持联网。进度按安装阶段显示。").foregroundStyle(.secondary)
                    Spacer()
                    Button("取消安装") {app.cancel()}.disabled(app.stopped || app.progress >= 0.98)
                }
            } else {
                VStack(alignment:.leading,spacing:12) {
                    Picker("安装版本",selection:$app.edition) {
                        Text("Lite  轻量版").tag("Lite")
                        Text("Full  离线版").tag("Full")
                    }.pickerStyle(.segmented).labelsHidden()
                    Text(app.edition=="Lite" ? "首次打开可下载约 6.09 GB 的模型，也可以导入已有文件。" : "安装时将本地已有的 11 个模型文件复制到应用内。请预留 12 GB。")
                        .font(.callout).foregroundStyle(.secondary)
                    pathRow("安装位置",(app.folder.path as NSString).abbreviatingWithTildeInPath,"folder")
                    if app.edition=="Full" { pathRow("模型目录",(app.models.path as NSString).abbreviatingWithTildeInPath,"models") }
                }.padding(17).background(.background,in:RoundedRectangle(cornerRadius:14))
                VStack(alignment:.leading,spacing:12) {
                    HStack {
                        Text("推理引擎来源").font(.headline)
                        Spacer()
                        Link("chenlu-hung / indextts2-mlx ↗",destination:upstream).font(.callout)
                    }
                    Picker("来源",selection:$app.online) {
                        Text("导入已授权源码包").tag(false)
                        Text("从上游 GitHub 获取").tag(true)
                    }.pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
                    if !app.online { pathRow("源码包",app.archive?.lastPathComponent ?? "请选择 a1cd1cd7 版本的 tar.gz 文件","archive") }
                    Text("安装器不含引擎和模型。上游未标明独立许可。安装时会从 GitHub 获取应用源码和编译依赖，只在当前 Mac 构建。").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Toggle("我确认有权获取、编译并在本机使用该引擎。",isOn:$app.permitted)
                }.padding(17).background(.background,in:RoundedRectangle(cornerRadius:14))
                HStack {
                    Label(app.status,systemImage:app.ready ? "checkmark.circle.fill" : app.checked ? "exclamationmark.triangle" : "gearshape")
                        .foregroundStyle(app.ready ? accent : Color.secondary).font(.callout)
                    Spacer()
                    Button("重新检测") { app.check() }.buttonStyle(.link).disabled(!app.checked)
                }
                if !app.problem.isEmpty { Text(app.problem).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true) }
                HStack {
                    if !app.problem.isEmpty {
                        Button("安装日志") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/IndexTTSMacInstaller")) }
                    }
                    Spacer()
                    Button("开始安装") {app.start()}.controlSize(.large).buttonStyle(.borderedProminent).disabled(!app.canStart).keyboardShortcut(.defaultAction)
                }
            }
        }.padding(26).frame(width:570).background(Color(nsColor:.windowBackgroundColor)).tint(accent)
    }
}

#if !PREVIEW
@main struct InstallerApp: App {
    @StateObject private var app=Wizard()
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate
    var body: some Scene {
        Window("安装 IndexTTSMac",id:"main") {
            SetupPage(app:app).onAppear {
                delegate.wizard=app
                app.check()
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps:true)
            }
        }.windowResizability(.contentSize)
    }
}
#endif
