import SwiftUI
import UniformTypeIdentifiers

struct MCPPanel: View {
    @ObservedObject var studio: Studio
    @State private var policy = MCPPolicy()
    @State private var active = [MCPTicket.State]()
    @State private var message = ""
    @State private var error = false
    @State private var editing = [Clip]()
    @State private var preparing = false
    @State private var loaded = false
    @State private var tab = 0

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                if loaded {
                    Toggle(policy.enabled ? "本机调用已启用" : "本机调用已停用",isOn:Binding(get:{policy.enabled},set:{ value in
                        update { $0.enabled = value }
                    })).toggleStyle(.switch).fontWeight(.medium).id(policy.enabled)
                } else { Text("读取授权…").foregroundStyle(.secondary) }
                Spacer()
                Button("自检",systemImage:"stethoscope") { check() }
                Button("复制配置",systemImage:"doc.on.doc") {
                    do {
                        let text = try MCPPolicy.configuration(Bundle.main.executableURL!)
                        NSPasteboard.general.clearContents()
                        guard NSPasteboard.general.setString(text,forType:.string) else { throw MCPError("COPY") }
                        feedback("已复制 mcpServers 配置。请粘贴到可信客户端并保持连接。")
                    } catch { feedback("配置复制失败",true) }
                }
            }
            Text("启用后，本账户下的客户端可使用下列音色。合成在本机完成，客户端可能外发内容。停用将中止任务，保留授权和已交付文件。").note()
            Picker("设置",selection:$tab) {
                Text("音色授权 · \(policy.voices.count)").tag(0)
                Text("输出位置").tag(1)
                Text("任务 · \(active.count)").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            if !message.isEmpty {
                Text(message).font(.callout).foregroundStyle(error ? Color.red : Color.studio).fixedSize(horizontal:false,vertical:true)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if tab==0 { voices }
                    else if tab==1 { destination }
                    else { jobs }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
            }
        }
        .task {
            await studio.refresh()
            while !Task.isCancelled {
                MCPPolicy.expire()
                if let p = try? MCPPolicy.read() { policy = p; loaded = true }
                else { loaded = false; feedback("无法读取本机授权，请检查目录权限。",true) }
                active = MCPTicket.active()
                try? await Task.sleep(for:.seconds(1))
            }
        }
    }
    private func feedback(_ text:String,_ failed:Bool = false) { message = text; error = failed }
    private func update(_ block:(inout MCPPolicy)throws->Void) {
        do { policy = try MCPPolicy.update(block); feedback("") }
        catch { feedback("更新失败，请检查目录或稍后重试。",true) }
    }

    @ViewBuilder private var voices: some View {
        HStack {
            Button("添加临时参考…",systemImage:"plus") { choose() }.disabled(preparing || !editing.isEmpty)
            if let clip = studio.clips[.voice] {
                Button("用当前选区") { editing = [clip] }.disabled(preparing || !editing.isEmpty)
            }
            Spacer()
            Text("1–15 秒 · 私有副本保留 2 小时").note()
        }
        if !editing.isEmpty {
            ForEach(editing.indices,id:\.self) { i in
                let clip = editing[i]
                HStack {
                    Text(clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("起点")
                    TextField("秒",value:$editing[i].selection.start,format:.number.precision(.fractionLength(0...3))).frame(width:70)
                    Text("终点")
                    TextField("秒",value:$editing[i].selection.end,format:.number.precision(.fractionLength(0...3))).frame(width:70)
                    Text("/ \(clip.duration, specifier:"%.2f") 秒")
                }
            }
            HStack {
                Button("取消") { editing = [] }
                Button("确认授权 \(editing.count) 个选区") {
                    let clips = editing
                    preparing = true
                    Task {
                        defer { preparing = false }
                        do {
                            try await Task.detached { try MCPPolicy.grantTemporary(clips) }.value
                            editing = []
                            policy = try MCPPolicy.read()
                            feedback("临时音色已授权，到期自动失效。")
                        } catch { feedback("未授权，请检查每个选区和文件，最多共 64 个音色。",true) }
                    }
                }.buttonStyle(.borderedProminent).disabled(editing.contains { !$0.selection.referenceOK || !$0.selection.fits($0.duration) })
            }.disabled(preparing)
        }
        if preparing { ProgressView().progressViewStyle(.linear) }
        ForEach(policy.voices) { voice in
            HStack {
                VStack(alignment:.leading) {
                    Text(voice.label).lineLimit(1)
                    if !voice.valid { Text("授权已失效").foregroundStyle(.red) }
                    else if let date = voice.expiry { Text("有效至 "+date.formatted(date:.abbreviated,time:.shortened)).note() }
                    else { Text("音色库 · 持续授权").note() }
                }
                Spacer()
                Button("复制 ID") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(voice.id.uuidString,forType:.string)
                }
                Button("撤销",role:.destructive) { update { $0.voices.removeAll { $0.id==voice.id } } }
            }
        }
        Divider()
        Text("音色库").font(.headline)
        Text("仅授权已获许可的人声。客户端会看到所授权音色的名称与 ID。移除库内原件、撤销或过期会中止关联任务。").note()
        if studio.voices.isEmpty { Text("可先在工作台存入音色，或直接添加临时参考。").note() }
        ForEach(studio.voices.filter { entry in !policy.voices.contains { $0.library==entry.id } }) { entry in
            HStack {
                Text(entry.name).lineLimit(1)
                Spacer()
                Button("授权此音色") {
                    do { try MCPPolicy.grant(entry); policy = try MCPPolicy.read(); feedback("") }
                    catch { feedback("无法授权，请核对音色文件。",true) }
                }
            }
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        guard (1...16).contains(urls.count) else { feedback("一次最多选择 16 个参考。",true); return }
        preparing = true
        Task {
            defer { preparing = false }
            do {
                editing = try await Task.detached { try urls.map { try AudioFiles.inspect($0,reference:true) } }.value
                feedback("请确认各项起点与终点，单位为秒。")
            } catch { feedback("音频读取失败，请选择至少 1 秒且不超过一小时的音频。",true) }
        }
    }
    private var destination: some View {
        VStack(alignment:.leading,spacing:14) {
            Label(policy.project == nil ? "托管输出" : "项目输出",systemImage:"folder").font(.headline)
            Text(policy.project?.url.path ?? "~/Library/Application Support/IndexTTSMac/MCPOutputs")
                .textSelection(.enabled).lineLimit(3)
            Text("托管成品保留 7 天，超过 500 MB 时按任务轮换。项目文件永不自动清理。更换位置将中止在途任务，不迁移已有成品。").note()
            HStack {
                Button("授权项目文件夹…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url {
                        update { $0.project = try DirectoryGrant(url) }
                    }
                }
                Button("恢复托管") { update { $0.project = nil } }.disabled(policy.project == nil)
                Button("在访达打开") {
                    do {
                        let dir = try policy.destination()
                        close(try dir.handle())
                        NSWorkspace.shared.open(dir.url)
                    } catch { feedback("输出位置不可用，请重新授权。",true) }
                }
            }
        }
    }
    @ViewBuilder private var jobs: some View {
        Text("所有本机连接共享 4 个任务名额，每次只合成一项。断开连接时取消未完成任务，已交付的文件可以在输出位置找到。").note()
        if active.isEmpty { Label("当前没有 MCP 任务",systemImage:"checkmark.circle").foregroundStyle(.secondary) }
        ForEach(active) { state in
            HStack {
                Text(state.id.uuidString.prefix(8)).monospaced()
                Text(["queued":"等待引擎","verifying":"校验模型","generating":"正在合成","cancelling":"正在停止"][state.phase] ?? "处理中")
                Spacer()
                Button("中止",role:.destructive) {
                    do { try state.interrupt(); feedback("已请求任务所有者停止。") }
                    catch { feedback("任务已结束或已请求中止。",true) }
                }
            }
        }
    }
    private func check() {
        let model = Studio.embedded ? Studio.standard : UserDefaults.standard.url(forKey:"model") ?? Studio.standard
        let resources = Bundle.main.resourceURL!
        feedback("正在检查模型与授权…")
        Task {
            do {
                let text = try await Task.detached {
                    try ModelAudit.preflight(model,resources:resources)
                    let p = try MCPPolicy.read()
                    let dir = try p.destination()
                    close(try dir.handle())
                    guard access(dir.url.path,W_OK)==0 else { throw MCPError("OUTPUT_UNAVAILABLE") }
                    return "模型轻检通过 · 输出可写 · 有效音色 \(p.voices.filter(\.valid).count) · "+(p.enabled ? "已启用" : "未启用")
                }.value
                feedback(text)
            } catch { feedback("自检未通过，请检查模型和输出授权。",true) }
        }
    }
}
