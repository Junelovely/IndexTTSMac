import SwiftUI

@MainActor final class TerminationDelegate: NSObject, NSApplicationDelegate {
    weak var studio: Studio?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let studio else { return .terminateNow }
        if !studio.busy && studio.transfers == 0 {
            studio.close {}
            return .terminateNow
        }
        studio.close { sender.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
}

struct StudioApp: App {
    @NSApplicationDelegateAdaptor(TerminationDelegate.self) private var termination
    @StateObject private var studio = Studio()
    var body: some Scene {
        Window(Studio.embedded ? "配音工作台 · 一体版" : "配音工作台", id: "studio") {
            WindowContent(studio: studio)
                .onAppear {
                    termination.studio = studio
                    NSApp.setActivationPolicy(.regular)
                    NSApp.activate(ignoringOtherApps: true)
                }
        }
        .defaultSize(width: min(1360,NSScreen.main?.visibleFrame.width ?? 1120),height:min(820,(NSScreen.main?.visibleFrame.height ?? 750)-36))
        .windowStyle(.hiddenTitleBar)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

struct WindowContent: View {
    @ObservedObject var studio: Studio
    @ObservedObject var recorder: Recorder
    @StateObject private var setup = ModelSetup()
    init(studio: Studio) { self.studio = studio; recorder = studio.recorder }
    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 1240
            let compact = geo.size.height < 710
            let gap: CGFloat = compact ? 11 : 16
            VStack(spacing:0) {
                header(compact).frame(height:compact ? 54 : 66).background(Color.card)
                Divider()
                HStack(alignment:.top,spacing:gap) {
                    if wide { references.frame(width:min(355,geo.size.width*0.255)) }
                    VStack(spacing:gap) {
                        Editor(studio:studio,recorder:recorder,compact:compact,wide:wide)
                        if !wide { Results(studio:studio,wide:false,compact:compact).disabled(recorder.active != nil) }
                    }
                    if wide {
                        VStack(spacing:gap) {
                            Results(studio:studio,wide:true,compact:compact).disabled(recorder.active != nil)
                            HistoryRail(studio:studio).disabled(recorder.active != nil)
                        }.frame(width:min(390,geo.size.width*0.27))
                    } else { references.frame(width:geo.size.width < 970 ? 300 : 324) }
                }.padding(gap)
            }.background(Color.workspace)
        }.frame(minWidth:860,minHeight:590)
        .tint(Color.studio)
        .sheet(item:$studio.drawer) { item in DrawerView(studio:studio,drawer:item).tint(Color.studio) }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if !studio.busy { studio.checkLinks() }
        }
        .onAppear { setup.startup(studio) }
        .task {
            while !Task.isCancelled {
                await Task.detached(priority:.utility) {
                    MCPTicket.reclaimAbandoned()
                    MCPPolicy.expire()
                    MCPOutput.rotate()
                }.value
                try? await Task.sleep(for:.seconds(60))
            }
        }
        .onDisappear { setup.pause() }
        .disabled(setup.shown)
        .accessibilityHidden(setup.shown)
        .overlay {
            if setup.shown {
                ZStack {
                    Color.black.opacity(0.24).ignoresSafeArea()
                    ModelSetupView(setup:setup,studio:studio)
                        .clipShape(RoundedRectangle(cornerRadius:22,style:.continuous))
                        .overlay(RoundedRectangle(cornerRadius:22,style:.continuous).stroke(.primary.opacity(0.08)))
                        .shadow(color:.black.opacity(0.22),radius:24,y:12)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)) { _ in
            setup.pause()
        }
    }
    var references: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Label("参考音色",systemImage:"person.wave.2").sectionLabel()
                SourcePanel(studio:studio,recorder:recorder,lane:.voice)
                    .disabled(recorder.active == .emotion)
                Divider()
                Emotions(recorder:recorder,studio:studio).disabled(recorder.active == .voice)
                Divider()
                Label("请使用已获授权的人声，建议选取 3–10 秒清晰独白。",systemImage:"checkmark.shield").note()
            }.padding(16).frame(maxWidth:.infinity,alignment:.leading)
        }.scrollIndicators(.automatic).panel(0).disabled(studio.busy)
    }
    func header(_ compact:Bool) -> some View {
        HStack(spacing:14) {
            Image(systemName:"waveform").font(.system(size:19,weight:.bold)).foregroundStyle(.white)
                .frame(width:33,height:33).background(LinearGradient(colors:[.teal,Color(red:0.01,green:0.41,blue:0.41)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:10))
            Text("配音工作台").font(.system(size:19,weight:.bold))
            Divider().frame(height:18)
            Menu {
                Text("IndexTTS 2.0 · MLX · FP32 · 25 步")
                Text(studio.model.path)
                Button(Studio.embedded ? "本次使用外部模型…" : "选择模型目录…") { setup.selectFolder(forImport:true,studio:studio) }
                Button(Studio.embedded ? "切回内置模型" : "默认目录") { setup.verify(Studio.standard,studio:studio) }
                Button("重新校验") { setup.verify(studio.model,studio:studio) }
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([studio.model]) }
                Divider()
                if Studio.embedded {
                    Text(studio.model == Studio.standard ? "正在使用内置 FP32 模型" : "下次启动将使用内置模型")
                } else {
                    Button("下载或导入模型…") { setup.shown = true }
                }
            } label: {
                HStack(spacing:6) {
                    Circle().fill(studio.checked ? Color.studio : .orange).frame(width:7,height:7)
                    Text(studio.checked ? "IndexTTS 2.0" : studio.modelState.rawValue)
                }
            }.menuStyle(.borderlessButton).fixedSize().help(studio.modelState.rawValue+" · FP32 · 25 步")
                .disabled(studio.busy || studio.transfers > 0 || recorder.active != nil)
            Spacer()
            Button("MCP",systemImage:"point.3.connected.trianglepath.dotted") { studio.drawer = .mcp }
                .help("本机调用、音色授权与运行任务").disabled(recorder.active != nil)
            Button("示例",systemImage:"sparkles.rectangle.stack") { studio.drawer = .examples }
                .disabled(studio.busy || studio.transfers > 0 || recorder.active != nil)
            Button(compact ? (studio.autoHistory ? "历史 · 自动保存" : "历史 · 仅临时") : "历史",systemImage:"clock.arrow.circlepath") { studio.drawer = .history }
                .keyboardShortcut("h",modifiers:[.command,.shift]).disabled(studio.busy || studio.transfers > 0 || recorder.active != nil)
            Button { studio.drawer = .logs } label: { Image(systemName:"list.bullet.rectangle") }.help("运行记录")
        }.buttonStyle(.plain).padding(.horizontal,20).background(Color.card)
    }
}

struct Editor: View {
    @ObservedObject var studio: Studio
    @ObservedObject var recorder: Recorder
    let compact: Bool
    let wide: Bool
    @FocusState private var focus: Bool
    @State private var advanced = false
    var body: some View {
        let feedback = studio.editorFeedback
        VStack(alignment:.leading,spacing:compact ? 9 : 14) {
            HStack {
                Label("配音稿",systemImage:"text.alignleft").sectionLabel()
                Spacer()
                Button(studio.seriesRun == nil ? "多情绪 · 分段 · 批量" : "试听台 · \(studio.seriesRun?.takes.count ?? 0)",systemImage:"rectangle.stack.badge.play") {
                    studio.drawer = .series
                }.buttonStyle(.borderless).disabled(recorder.active != nil)
                Text("\(studio.script.count) / 12000").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button { studio.drawer = .editor } label: { Image(systemName:"arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.plain).help("专注写稿 ⇧⌘E").keyboardShortcut("e",modifiers:[.command,.shift]).disabled(studio.busy)
            }
            ZStack(alignment:.topLeading) {
                TextEditor(text:$studio.script).focused($focus).scrollContentBackground(.hidden)
                    .font(.system(size:17)).lineSpacing(7).padding(9).disabled(studio.busy)
                if studio.script.isEmpty {
                    Text(compact ? "输入或粘贴稿件，换行指定停顿…" : "在这里输入或粘贴稿件…\n\n换行指定停顿，长稿会按词元上限自动分段。")
                        .font(.system(size:15)).foregroundStyle(.secondary.opacity(0.72)).padding(14).allowsHitTesting(false)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                .background(Color.workspace.opacity(0.54),in:RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(focus ? Color.studio.opacity(0.65) : Color.primary.opacity(0.045)))
            PlaybackWarning(studio:studio)
            if let run = studio.inlineRun, run.count > 1 {
                InlinePreview(studio:studio,run:run).disabled(recorder.active != nil)
            } else if wide && !compact { ReadingStrip(studio:studio) }
            HStack(spacing:14) {
                Button("分段预览",systemImage:"list.number") { studio.drawer = .preview }.disabled(studio.inputIssue != nil)
                Button("高级参数",systemImage:"slider.horizontal.3") { advanced = true }
                    .popover(isPresented:$advanced) { Advanced(studio:studio) }
                Spacer()
                Text("\(studio.gap) ms").foregroundStyle(.secondary).monospacedDigit().help("段间停顿")
            }.buttonStyle(.plain).disabled(studio.busy)
            Divider()
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:5) {
                    if studio.busy {
                        if let fraction = studio.progress { ProgressView(value:fraction) }
                        else { ProgressView().progressViewStyle(.linear) }
                    }
                    Text(feedback.message).font(.system(size:12)).foregroundStyle(feedback.error ? .red : Color.secondary)
                        .lineLimit(2).help(feedback.message)
                    if !compact && !studio.busy {
                        Button(studio.autoHistory ? "自动保留历史" : "仅临时保存",systemImage:studio.autoHistory ? "internaldrive" : "lock") {
                            studio.drawer = .history
                        }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).disabled(recorder.active != nil)
                    }
                }
                Spacer(minLength:0)
                if studio.busy {
                    Button("取消") { studio.cancel() }.controlSize(.large).keyboardShortcut(.cancelAction).disabled(studio.saving)
                } else {
                    Button { studio.start() } label: {
                        Label("生成配音",systemImage:"waveform").font(.system(size:14,weight:.semibold))
                            .padding(.horizontal,9).padding(.vertical,4)
                    }.buttonStyle(GenerateStyle())
                        .keyboardShortcut(.return,modifiers:.command).help("生成配音 ⌘↩")
                        .disabled(feedback.disabled || studio.transfers > 0 || recorder.active != nil)
                }
            }.frame(minHeight:compact ? 37 : 46)
        }.panel(compact ? 14 : 18)
    }
}

struct Results: View {
    @ObservedObject var studio: Studio
    let wide: Bool
    let compact: Bool
    var body: some View {
        let lane = studio.currentLane
        VStack(alignment:.leading,spacing:compact ? 9 : 13) {
            HStack {
                Label("成品试听",systemImage:"headphones").sectionLabel()
                Spacer()
                Picker("对比",selection:$studio.currentLane) {
                    Text("A 当前").tag(Lane.result)
                    Text("B 对照").tag(Lane.comparison)
                }.labelsHidden().pickerStyle(.segmented).frame(width:148)
                    .onChange(of:studio.currentLane) { _,_ in if studio.playingLane != nil { studio.stop() } }
            }
            if studio.loading.contains(lane) { ProgressView().frame(maxWidth:.infinity,minHeight:90) }
            else if studio.clips[lane] != nil {
                WavePanel(studio:studio,lane:lane,height:wide ? (compact ? 74 : 125) : (compact ? 46 : 80))
                HStack {
                    if lane == .result {
                        Button("保留为 B",systemImage:"rectangle.on.rectangle") { studio.pin() }
                    } else { Button("更换对照") { studio.drawer = .history } }
                    Spacer()
                    Button("导出 WAV…",systemImage:"arrow.down.to.line") { studio.export(lane,selected:false) }
                }.buttonStyle(.borderless)
            } else {
                VStack(spacing:9) {
                    Image(systemName:lane == .result ? "waveform.circle" : "square.stack.3d.up")
                        .font(.system(size:compact ? 28 : 40,weight:.light)).foregroundStyle(Color.studio)
                    Text(studio.issues[lane] ?? (lane == .result ? "生成后在这里试听和导出" : "从历史选择，或将当前成品保留为 B"))
                        .font(.system(size:13,weight:.medium)).multilineTextAlignment(.center)
                    if lane == .comparison { Button("查看历史") { studio.drawer = .history }.buttonStyle(.link) }
                    else if !compact { Text("22.05 kHz   ·   单声道   ·   WAV").note() }
                    if lane == .result && studio.output != nil && studio.issues[lane] != nil {
                        Button("直接导出成品…") { if let url = studio.output { studio.exportHistory(url) } }
                    }
                }.frame(maxWidth:.infinity,minHeight:wide ? (compact ? 122 : 195) : (compact ? 77 : 114))
                    .background(Color.workspace.opacity(0.5),in:RoundedRectangle(cornerRadius:10))
            }
        }.panel(compact ? 13 : 17).disabled(studio.busy)
    }
}

struct HistoryRail: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("最近生成",systemImage:"clock").sectionLabel()
                Spacer()
                Button("全部历史") { studio.drawer = .history }.buttonStyle(.link)
            }
            Toggle("自动保留历史",isOn:$studio.autoHistory).toggleStyle(.switch).controlSize(.small)
            Text(studio.autoHistory ? "本机保留成品、稿件、设置、参考路径和麦克风录音，最多 50 条 / 500 MB。" : "当前仅临时保存，退出前请导出。开启后保留成品、稿件、设置、参考路径和录音。").note()
            Divider()
            ScrollView {
                LazyVStack(spacing:10) {
                    if studio.history.isEmpty {
                        VStack(alignment:.leading,spacing:14) {
                            Text("暂无本地历史").note()
                            Divider()
                            Label("对比两个版本",systemImage:"square.stack.3d.up").font(.headline)
                            Text("将满意的成品保留为 B，再调整情感生成 A。切换上方标签即可听出不同。").note()
                            Button("浏览稿件与情感示例",systemImage:"sparkles") { studio.drawer = .examples }.buttonStyle(.link)
                        }.frame(maxWidth:.infinity,alignment:.leading).padding(.top,4)
                    }
                    ForEach(studio.history.prefix(10)) { item in
                        Button {
                            studio.stop()
                            studio.load(studio.vault.audio(item),into:.comparison)
                            studio.currentLane = .comparison
                        } label: {
                            HStack {
                                Image(systemName:"waveform").foregroundStyle(Color.studio)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(item.name).lineLimit(1)
                                    Text(item.date.formatted(date:.abbreviated,time:.shortened)).note()
                                }
                                Spacer()
                                Text("→ B").foregroundStyle(.secondary)
                            }.padding(9).background(Color.workspace.opacity(0.7),in:RoundedRectangle(cornerRadius:9))
                        }.buttonStyle(.plain).help("作为 B 对照")
                    }
                }
            }
        }.panel().disabled(studio.busy).task { await studio.refresh() }
    }
}

/// Preview uses the small tokenizer only, off the UI thread after typing pauses.
struct ReadingStrip: View {
    @ObservedObject var studio: Studio
    @State private var lines = [Segment]()
    @State private var invalid = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("朗读分段",systemImage:"text.line.first.and.arrowtriangle.forward").font(.headline)
                Spacer()
                Text(studio.checked ? "\(lines.count) 段  ·  上限 \(studio.settings.maxTextTokensPerSegment) 词元" : "字符估算").note()
            }
            if lines.isEmpty {
                Text(invalid ? "无法预览，请检查稿件和分词器。" : "输入稿件后，在这里核对日期、金额和停顿位置。").note()
            } else {
                ForEach(Array(lines.prefix(3).indices),id:\.self) { n in
                    let line = lines[n]
                    HStack(spacing:9) {
                        Text(String(format:"%02d",n+1)).font(.caption.monospacedDigit().bold()).foregroundStyle(Color.studio)
                            .padding(5).background(Color.studio.opacity(0.09),in:RoundedRectangle(cornerRadius:6))
                        Text(line.text).lineLimit(1)
                        Spacer(minLength:0)
                        Text("\(line.size) "+(line.pieces == nil ? "字" : "词元")).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id:Key(text:studio.script,model:studio.checked ? studio.model : nil,limit:studio.settings.maxTextTokensPerSegment)) {
            let key = Key(text:studio.script,model:studio.checked ? studio.model : nil,limit:studio.settings.maxTextTokensPerSegment)
            lines = []
            invalid = false
            guard Script.issue(key.text) == nil else { return }
            do {
                try await Task.sleep(for:.milliseconds(380))
                let work = Task.detached(priority:.utility) {
                    try Plan.rows(key.text,limit:key.limit,tokenizer:key.model.map { try Plan.verifiedTokenizer($0) })
                }
                let value = try await withTaskCancellationHandler(operation:{try await work.value},onCancel:{ work.cancel() })
                if !Task.isCancelled { lines = value }
            } catch { if !Task.isCancelled { invalid = true } }
        }
    }
    struct Key: Equatable { let text: String; let model: URL?; let limit: Int }
}

struct GenerateStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal,12).frame(height:42)
            .foregroundStyle(.white)
            .background(LinearGradient(colors:[Color(red:0.015,green:0.57,blue:0.51),Color(red:0.01,green:0.405,blue:0.39)],startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:12))
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.46)
    }
}

struct PlaybackWarning: View {
    @ObservedObject var studio: Studio
    var body: some View {
        if let issue = studio.playbackIssue {
            HStack {
                Label(issue,systemImage:"speaker.slash.fill").foregroundStyle(.red)
                Spacer()
                Button { studio.playbackIssue = nil } label: { Image(systemName:"xmark.circle") }
                    .buttonStyle(.plain).accessibilityLabel("关闭播放提示")
            }.font(.callout)
        }
    }
}

struct InlinePreview: View {
    @ObservedObject var studio: Studio
    let run: SeriesRun

    var body: some View {
        let i = min(studio.listenIndex,run.count-1)
        let take = run.takes[i]
        let active = studio.playingShelf === run.shelf || studio.following != nil
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:8) {
                Label("\(run.takes.count)/\(run.count) 就绪",systemImage:"waveform").foregroundStyle(Color.studio)
                Spacer(minLength:0)
                Text("第 \(i+1) 段").monospacedDigit()
                Stepper("选择分段",value:Binding(get:{i},set:{ studio.stop(); studio.listenIndex = $0 }),
                        in:0...max(0,run.takes.count-1)).labelsHidden().disabled(run.takes.count < 2)
                if active {
                    Button("停止",systemImage:"stop.fill") { studio.stop() }
                } else {
                    Button("试听") { studio.audition(i,continuous:false) }.disabled(take == nil)
                    Button("接续试听") { studio.audition(i,continuous:true) }
                        .disabled(take == nil).help("从所选段开始顺序播放，后续未生成时等待")
                }
            }.controlSize(.small)
            if let message = studio.continuationMessage {
                Text(message).foregroundStyle(.secondary)
            } else if !studio.inlineNotice.isEmpty {
                Text(studio.inlineNotice).foregroundStyle(.secondary)
            } else if run.parts.indices.contains(i) {
                Text((take == nil ? "等待生成" : run.ended ? "任务快照" : "当前任务") + " · " + run.parts[i].text)
                    .foregroundStyle(.secondary).lineLimit(1).help(run.parts[i].text)
            }
        }.font(.callout).padding(9).background(Color.studio.opacity(0.08),in:RoundedRectangle(cornerRadius:9))
    }
}
