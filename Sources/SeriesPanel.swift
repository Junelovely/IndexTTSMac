import SwiftUI

struct SeriesPanel: View {
    @ObservedObject var studio: Studio
    @State private var tab = 0
    var sections: Bool { tab == 1 }
    var dialogue: Bool { tab == 2 }
    var body: some View {
        let feedback = dialogue ? studio.dialogueFeedback : studio.seriesFeedback(variants:!sections)
        VStack(alignment:.leading,spacing:10) {
            Picker("生成方式",selection:$tab) {
                Text("短句 · 多情绪").tag(0)
                Text("长稿 · 分段试听").tag(1)
                Text("批量台词").tag(2)
            }.pickerStyle(.segmented).labelsHidden().disabled(studio.busy)
            if dialogue {
                Text("每行一条，忽略空行。2–16 条，每条限一个分段、最多 120 字。共用当前音色、情绪和参数，种子逐条加一。").note()
                TextEditor(text:$studio.dialogueText).font(.body).lineSpacing(4)
                    .scrollContentBackground(.hidden).padding(6)
                    .background(Color.card,in:RoundedRectangle(cornerRadius:8)).frame(height:92)
                    .accessibilityLabel("独立台词，每行一条").disabled(studio.busy)
            } else if sections {
                Text("按当前稿件和参数生成，逐段就绪后可试听。全稿完成后可按任务快照重做单段。").note()
            } else {
                Text("同音色、单段短稿（最多 120 字）。选择 2–4 种情绪，使用下列预设替代当前情感。").note()
                HStack(spacing:18) {
                    ForEach(Mood.allCases,id:\.self) { mood in
                        Toggle(mood.name,isOn:Binding(get:{ studio.chosen.contains(mood) },set:{ on in
                            if on { studio.chosen.insert(mood) } else { studio.chosen.remove(mood) }
                        }))
                    }
                    Spacer()
                    Toggle("随机原型",isOn:$studio.randomVersions)
                }.disabled(studio.busy)
            }
            HStack {
                Button(dialogue ? "生成 \(studio.dialogueLines.count) 条" : sections ? "分段生成" : "生成多版本",systemImage:"waveform") {
                    if dialogue { studio.startDialogue() } else if sections { studio.start(series:SeriesRequest(moods:[])) } else { studio.startVariants() }
                }.buttonStyle(.borderedProminent)
                    .disabled(feedback.disabled)
                if studio.busy && !studio.saving { Button("取消任务") { studio.cancel() } }
                Text(feedback.message)
                    .foregroundStyle(feedback.error ? Color.red : .secondary).lineLimit(2).help(feedback.message)
            }
            if studio.busy, let progress = studio.progress { ProgressView(value:progress) }
            if !studio.seriesNotice.isEmpty { Text(studio.seriesNotice).foregroundStyle(Color.studio) }
            Divider()
            if let run = studio.seriesRun {
                VStack(alignment:.leading,spacing:4) {
                    if let lines = run.request.dialogue {
                        Text("批量快照 · \(lines.count) 条 · \(run.takes.count) 条就绪").fontWeight(.medium)
                    } else {
                        Text((run.request.variants ? "版本" : "分段")+"快照 · "+run.source.script).lineLimit(1).help(run.source.script)
                    }
                    Text(run.request.independent ? "仅选为 A 时按任务历史开关保存。新任务替换临时列表。" : "重做仅用此快照，替换该段并重新拼接成 A。新任务替换临时列表。").note()
                }
                ScrollView {
                    LazyVStack(spacing:8) {
                        ForEach(0..<run.count,id:\.self) { index in row(run,index) }
                    }
                }
            } else {
                ContentUnavailableView("完成一项即可试听或导出",systemImage:"waveform",description:Text("临时列表在新试听任务开始或退出时清理。"))
            }
        }.onAppear {
            if studio.seriesRun?.request.dialogue != nil { tab = 2 }
            else if studio.seriesRun?.request.variants == false { tab = 1 }
        }
    }

    func row(_ run: SeriesRun,_ i: Int) -> some View {
        HStack(spacing:10) {
            Text("\(i+1)").monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment:.leading,spacing:4) {
                if let lines = run.request.dialogue {
                    Text(lines[i]).lineLimit(2).help(lines[i])
                } else if run.request.variants {
                    Text(run.request.moods[i].name)
                } else {
                    let segment = run.parts[i]
                    Text("原稿第 \(segment.line) 行 · \(segment.size) 词元").note()
                    Text(segment.text).lineLimit(2).help(segment.text)
                }
                if let take = run.takes[i] { Text("种子 \(take.seed)").note().lineLimit(1) }
            }
            Spacer()
            if let take = run.takes[i] {
                Button(studio.playing == take.url ? "停止" : "试听") { studio.hear(take) }
                if run.request.independent {
                    Button("选为 A") { Task { await studio.adopt(i) } }
                        .disabled(studio.transfers > 0 || studio.busy && run.ended)
                } else {
                    Button(run.redoIndex == i ? "重做中" : "重做此段") { studio.redo(i) }
                        .disabled(studio.busy || studio.transfers > 0 || !run.complete)
                }
                Button("导出…") { studio.saveTake(take,index:i) }.disabled(studio.transfers > 0)
            } else {
                Text(run.errors[i] ?? (run.ended ? "未完成" : run.current == i ? "正在生成…" : "等待中"))
                    .foregroundStyle(run.errors[i] == nil ? Color.secondary : .red)
            }
        }.padding(12).background(Color.card,in:RoundedRectangle(cornerRadius:10))
    }
}
