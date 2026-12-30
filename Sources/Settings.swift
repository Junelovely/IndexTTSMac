import SwiftUI

struct Setting: View {
    let label: String
    @Binding var value: Float
    var range: ClosedRange<Float> = 0...1
    var step: Float = 0.01
    var body: some View {
        HStack {
            Text(label).frame(minWidth:64,alignment:.leading)
            Slider(value:$value,in:range,step:step).labelsHidden().accessibilityLabel(label)
            TextField(label,value:Binding(get:{value},set:{v in
                if v.isFinite { value = min(range.upperBound,max(range.lowerBound,v)) }
            }),format:.number.precision(.fractionLength(0...2)))
                .monospacedDigit().multilineTextAlignment(.trailing).textFieldStyle(.roundedBorder).frame(width:54)
        }
    }
}

struct EmotionControl: View {
    let index: Int
    @Binding var value: Float
    static let icons = ["sun.max.fill","flame.fill","cloud.rain.fill","wind","leaf.fill","moon.fill","sparkles","water.waves"]
    static let colors: [Color] = [.orange,.red,.blue,.purple,.green,.indigo,.pink,.studio]
    var body: some View {
        VStack(spacing:3) {
            HStack(spacing:4) {
                Image(systemName:Self.icons[index]).foregroundStyle(Self.colors[index]).frame(width:15)
                Text(Mix.names[index]).lineLimit(1)
                Spacer(minLength:0)
                TextField("0",value:Binding(get:{ Mix.percent(value) },set:{value = Float(min(100,max(0,$0)))/100}),format:.number)
                    .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width:37)
                    .help("输入百分比（0–100）").accessibilityLabel(Mix.names[index]+"百分比")
                Button { value = 0 } label: { Image(systemName:"arrow.uturn.backward").font(.caption) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("复位"+Mix.names[index])
            }
            Slider(value:$value,in:0...1,step:0.01).accessibilityLabel(Mix.names[index])
                .tint(Self.colors[index]).controlSize(.small)
        }
    }
}

struct Emotions: View {
    @ObservedObject var recorder: Recorder
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack {
                Label("情感表达",systemImage:"theatermasks").sectionLabel()
                Spacer()
                if studio.mode == 2 {
                    Menu("预设") {
                        ForEach(Array(Sample.local.enumerated()),id:\.offset) { i,preset in
                            Button(["亲切","沉静","活力"][i]) { studio.levels = preset.levels; studio.strength = 1 }
                        }
                    }.fixedSize().controlSize(.small)
                }
            }
            Picker("情感来源",selection:$studio.mode) {
                Text("随音色").tag(0)
                Text("参考音频").tag(1)
                Text("手动八维").tag(2)
            }.pickerStyle(.segmented).labelsHidden().disabled(recorder.active != nil)
            if studio.mode == 0 {
                Text("保留说话人原有的情绪和语气。").note()
            } else if studio.mode == 1 {
                SourcePanel(studio:studio,recorder:studio.recorder,lane:.emotion)
                Setting(label:"融合强度",value:$studio.strength)
                Text("0 保留原声，1 使用独立参考的情绪。").note()
            } else {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:118),spacing:15)],spacing:10) {
                    ForEach(0..<8,id:\.self) { i in EmotionControl(index:i,value:$studio.levels[i]) }
                }
                Divider()
                Setting(label:"整体强度",value:$studio.strength)
                HStack {
                    Text("原声余量 \(Mix.percent(Mix.weights(studio.levels,strength:studio.strength).1))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("全部复位") {
                        studio.levels = Array(repeating:0,count:8)
                        studio.strength = 1
                        studio.randomEmotion = false
                    }.buttonStyle(.link)
                }
                Toggle("随机采样情绪原型",isOn:$studio.randomEmotion).toggleStyle(.switch).controlSize(.small)
                Text(studio.randomEmotion ? "按种子从每组矩阵抽取情绪原型，滑块比例不变。" : "每组选择最接近参考音色的原型。总和超过 100% 时先归一，再乘整体强度。").note()
            }
        }.onChange(of:studio.mode) { _,_ in studio.stop() }
    }
}

struct Advanced: View {
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("高级参数").font(.title3.bold())
                Spacer()
                Button("恢复默认值") { studio.resetParameters() }.buttonStyle(.link)
            }
            Setting(label:"温度",value:$studio.settings.temperature,range:0.1...1.5)
            Text("温度越低越稳定，越高越有变化。").note()
            Stepper("候选数量 Top K    \(studio.settings.topK)",value:$studio.settings.topK,in:2...100)
            Setting(label:"Top P",value:$studio.settings.topP,range:0.1...1)
            Text("先保留 K 个候选，再按累积概率 P 筛选。").note()
            Setting(label:"重复惩罚",value:$studio.settings.repetitionPenalty,range:1...20,step:0.1)
            Text("增大可抑制重复，过高可能影响吐字。").note()
            Divider()
            Stepper("每段上限    \(studio.settings.maxTextTokensPerSegment) 词元",value:$studio.settings.maxTextTokensPerSegment,in:32...180)
            Stepper("段间停顿    \(studio.gap) 毫秒",value:$studio.gap,in:0...1000,step:20)
            HStack {
                Text("种子")
                TextField("留空自动生成",text:$studio.seedText).textFieldStyle(.roundedBorder)
                Button("随机") { studio.seedText = String(UInt64.random(in:0...UInt64.max)) }
            }
            if !studio.seedText.isEmpty && UInt64(studio.seedText) == nil {
                Text("请输入 0 到 18446744073709551615 的整数").foregroundStyle(.red)
            }
            Toggle("性能诊断 · 查看运行记录（可能减慢生成）",isOn:$studio.profiling).controlSize(.small)
            Text("固定种子可复用采样设置，不保证逐样本一致。").note()
        }.monospacedDigit().padding(20).frame(width:360)
    }
}
