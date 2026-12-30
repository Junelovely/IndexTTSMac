import SwiftUI

struct SaveVoice: View {
    @ObservedObject var studio: Studio
    let clip: Clip
    @State private var name = ""
    @State private var category = ""
    @State private var error = ""
    @State private var saving = false
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("存入音色库").font(.headline)
            Text("保存当前选区的独立 WAV 副本。").note()
            TextField("音色名称",text:$name)
            TextField("分类，如旁白、角色",text:$category)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("保存") {
                    guard studio.beginSave("正在保存音色…") else { return }
                    saving = true
                    Task {
                        defer { studio.endSave() }
                        do {
                            _ = try await studio.vault.saveVoice(clip,name:name,category:category)
                            await studio.refresh()
                            studio.status = "音色已保存"
                            dismiss()
                        } catch {
                            self.error = "保存失败，请检查名称、音频与可用空间"
                            studio.fail(self.error)
                            saving = false
                        }
                    }
                }.keyboardShortcut(.defaultAction).disabled(saving || name.isEmpty || name.count > 80 || category.count > 32)
            }
        }.textFieldStyle(.roundedBorder).padding(20).frame(width:300)
    }
}

struct LibraryView: View {
    @ObservedObject var studio: Studio
    let kind: CollectionKind
    @State private var search = ""
    @State private var pending: Entry?
    @State private var confirm = false
    @Environment(\.dismiss) var dismiss
    var isHistory: Bool { kind == .history }
    var items: [Entry] {
        (isHistory ? studio.history : studio.voices).filter {
            search.isEmpty || ($0.category+" "+$0.name).localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if isHistory {
                Toggle("自动保存成功的配音到此 Mac",isOn:$studio.autoHistory).toggleStyle(.switch)
                Text("保留成品、稿件、情绪与采样参数、引用路径和选区，麦克风录音会随记录复制。仅轮换应用管理的历史，最多 50 条或 500 MB。关闭后新结果仅临时保存。").note()
            } else {
                Text("独立保存参考选区。在主界面载入音色后，可将选区命名并分类。").note()
            }
            HStack {
                TextField(isHistory ? "搜索稿件开头" : "搜索名称或分类",text:$search).textFieldStyle(.roundedBorder)
                Button("打开目录",systemImage:"folder") { NSWorkspace.shared.open(studio.vault.folder(kind)) }
                if isHistory { Button("清空历史",role:.destructive) { pending = nil; confirm = true }.disabled(studio.history.isEmpty) }
            }
            if let notice = studio.libraryNotice {
                Label(notice.message,systemImage:notice.error ? "exclamationmark.triangle.fill" : "info.circle")
                    .foregroundStyle(notice.error ? Color.red : Color.studio)
                    .font(.callout).fixedSize(horizontal:false,vertical:true)
            }
            ScrollView {
                LazyVStack(spacing:10) {
                    if items.isEmpty { ContentUnavailableView(isHistory ? "暂无匹配的历史" : "暂无匹配的音色",systemImage:"tray") }
                    ForEach(items) { item in
                        let url = studio.vault.audio(item)
                        VStack(alignment:.leading,spacing:8) {
                            HStack {
                                Text(item.name).font(.headline).lineLimit(1)
                                Spacer()
                                Text(item.date.formatted(date:.abbreviated,time:.shortened)).note()
                            }
                            if let job = item.job {
                                Text("\(job.levels != nil ? "手动八维" : job.reference == nil ? "随音色" : "参考情绪") · \(job.script.count) 字 · 种子 \(job.seed.map(String.init) ?? "自动")").note()
                                if item.missingVoice || item.missingEmotion {
                                    Text("参考文件已失效，恢复后请重新指定").foregroundStyle(.red)
                                }
                            } else { Text(item.category.isEmpty ? "未分类" : item.category).note() }
                            HStack {
                                Button(studio.playing == url ? "停止" : "试听") { studio.play(url) }
                                if isHistory {
                                    Button("对比 B") {
                                        studio.stop(); studio.load(url,into:.comparison); studio.currentLane = .comparison; dismiss()
                                    }
                                    Button("恢复稿件和参数") { studio.restore(item); dismiss() }
                                    Button("导出 WAV…") { studio.exportHistory(url) }
                                } else {
                                    Button("用作音色") { studio.load(url,into:.voice); dismiss() }
                                    Button("用作情绪") { studio.mode = 1; studio.load(url,into:.emotion); dismiss() }
                                }
                                Spacer()
                                Button("移除",role:.destructive) { pending = item; confirm = true }
                            }
                        }.padding(14).background(Color.card,in:RoundedRectangle(cornerRadius:12))
                    }
                }
            }
        }.disabled(studio.saving).task { studio.libraryNotice = nil; await studio.refresh() }.onDisappear { studio.stop() }
        .alert(pending == nil ? "清空本地历史？" : "移除此记录？",isPresented:$confirm) {
            Button("取消",role:.cancel) {}
            Button("移除",role:.destructive) {
                let item = pending
                Task { await studio.removeFromLibrary(item) }
            }
        } message: {
            Text(isHistory ? "只移除受管理的历史副本，外部原件、音色库和用户导出不会删除。" : "仅删除音色库副本。引用它的历史需重新指定音色。")
        }
    }
}

extension Studio {
    func exportHistory(_ url:URL) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "历史配音.wav"
        panel.message = "请选择新文件名"
        libraryNotice = nil
        let dest = panel.runModal() == .OK ? panel.url : nil
        Task { await exportHistory(url,to:dest) }
    }
}

struct DrawerView: View {
    @ObservedObject var studio: Studio
    let drawer: Drawer
    @Environment(\.dismiss) var dismiss
    @State private var rows = [Segment]()
    @State private var error = ""

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text(drawer.rawValue).font(.title2.bold())
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Divider()
            if drawer == .series || drawer == .history || drawer == .voices {
                PlaybackWarning(studio:studio)
            }
            switch drawer {
            case .mcp: MCPPanel(studio:studio)
            case .series: SeriesPanel(studio:studio)
            case .history: LibraryView(studio:studio,kind:.history)
            case .voices: LibraryView(studio:studio,kind:.voices)
            case .logs:
                ScrollView {
                    Text(studio.diagnostics.suffix(80).joined(separator:"\n"))
                        .font(.body.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                }
            case .editor:
                TextEditor(text:$studio.script).font(.system(size:19)).lineSpacing(8).padding(12)
                    .background(Color.card,in:RoundedRectangle(cornerRadius:12))
                Text(studio.inputIssue ?? "\(studio.script.count) 字").foregroundStyle(.secondary)
            case .examples:
                Text("选择预设可更换稿件和情感，保留当前参考音色。").note()
                if FileManager.default.fileExists(atPath:Sample.base.appendingPathComponent("cases.jsonl").path) {
                    Button("导入 YZY 自带示例",systemImage:"square.and.arrow.down") {
                        Task {
                            do { studio.samples = try await Task.detached { try Sample.read() }.value; error = "" }
                            catch { self.error = "未找到完整的 YZY 示例，可直接使用本地预设。" }
                        }
                    }
                }
                ScrollView {
                    ForEach(Sample.local + studio.samples) { item in
                        Button {
                            studio.use(item)
                            dismiss()
                        } label: {
                            HStack {
                                VStack(alignment:.leading,spacing:6) {
                                    Text(item.voice == nil ? "稿件预设 · \(["亲切","沉静","活力"][item.id-101])" : "示例 \(item.id)  ·  "+["随音色","参考情绪","手动八维"][item.mode])
                                        .fontWeight(.semibold).foregroundStyle(Color.studio)
                                    Text(item.text).lineLimit(2).multilineTextAlignment(.leading)
                                }
                                Spacer()
                                Image(systemName:"arrow.up.left")
                            }.padding(14).background(Color.card,in:RoundedRectangle(cornerRadius:12))
                        }.buttonStyle(.plain)
                    }
                }
            case .preview:
                Text(studio.checked ? "实际词元 · 每段上限 \(studio.settings.maxTextTokensPerSegment) · 共 \(rows.count) 段" : "模型未校验，仅按字符近似预览").note()
                ScrollView {
                    LazyVStack(spacing:12) {
                        ForEach(rows.indices,id:\.self) { i in
                            HStack(alignment:.firstTextBaseline,spacing:16) {
                                Text(String(format:"%02d",i+1)).foregroundStyle(.secondary)
                                Text(rows[i].text).lineSpacing(5).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                                Text("\(rows[i].size) "+(rows[i].pieces == nil ? "字" : "词元")).monospacedDigit().foregroundStyle(Color.studio)
                            }.padding(12).background(Color.card,in:RoundedRectangle(cornerRadius:12))
                        }
                    }
                }.task(id:studio.checked ? studio.model : nil) {
                    rows = []
                    error = ""
                    let text = studio.script, folder = studio.checked ? studio.model : nil
                    let limit = studio.settings.maxTextTokensPerSegment
                    do {
                        let prepared = try await Task.detached {
                            try Plan.rows(text,limit:limit,tokenizer:folder.map { try Plan.verifiedTokenizer($0) })
                        }.value
                        if !Task.isCancelled { rows = prepared }
                    } catch {
                        if !Task.isCancelled { self.error = (error as? Failure)?.message ?? "分词器无法读取，请重新校验模型" }
                    }
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Spacer(minLength:0)
        }.padding(22).frame(width:drawer == .editor ? 760 : 630,height:500)
    }
}
