import SwiftUI
import UniformTypeIdentifiers

func seconds(_ t: Double) -> String {
    let ticks = Int((max(0,t)*100).rounded())
    return String(format:"%02d:%02d.%02d",ticks/6000,(ticks/100)%60,ticks%100)
}

struct WaveBars: View {
    @ObservedObject var studio: Studio
    let clip: Clip
    let lane: Lane
    let accent: Color
    enum Drag { case first, last, seek, move }
    @State private var drag: Drag?
    @State private var origin = 0.0

    var body: some View {
        GeometryReader { geo in
            let width = max(1,geo.size.width-14)
            let range = clip.viewport
            let cursor = studio.playingLane == lane ? studio.playingTime : clip.cursor
            let factor = width / range.duration
            let left = 7 + (clip.selection.start-range.start)*factor
            let right = 7 + (clip.selection.end-range.start)*factor
            let current = 7 + (cursor-range.start)*factor
            Canvas { context,size in
                let h = size.height
                let band = CGRect(x:left,y:0,width:right-left,height:h)
                context.fill(Path(band),with:.color(accent.opacity(0.10)))
                let count = max(1,Int(width/3.5))
                let samples = Double(clip.peaks.count)/clip.duration
                for bar in 0..<count {
                    let t = range.start + Double(bar)*range.duration/Double(count)
                    let index = min(clip.peaks.count-1,max(0,Int(t*samples)))
                    let end = min(clip.peaks.count,max(index+1,Int((t+range.duration/Double(count))*samples)))
                    let peak = Double(clip.peaks[index..<end].max() ?? 0)
                    let magnitude = max(1.5,min(h-12,sqrt(peak)*(h-10)))
                    let x = 7 + (Double(bar)+0.5)*width/Double(count)
                    let color = x >= left && x <= right ? accent : Color.secondary.opacity(0.5)
                    let barPath = Path(roundedRect:CGRect(x:x-1.1,y:(h-magnitude)/2,width:2.2,height:magnitude),cornerRadius:1.1)
                    context.fill(barPath,with:.color(color.opacity(x < current ? 0.52 : 0.95)))
                }
                context.fill(Path(CGRect(x:current-0.8,y:0,width:1.6,height:h)),with:.color(.primary))
                for x in [left,right] {
                    context.fill(Path(CGRect(x:x-0.9,y:0,width:1.8,height:h)),with:.color(accent))
                    context.fill(Path(roundedRect:CGRect(x:x-4,y:h/2-10,width:8,height:20),cornerRadius:3),with:.color(accent))
                    context.fill(Path(CGRect(x:x-0.6,y:h/2-5,width:1.2,height:10)),with:.color(.white))
                }
            }
            .background(accent.opacity(0.045),in:RoundedRectangle(cornerRadius:8))
            .clipShape(RoundedRectangle(cornerRadius:8))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                guard !studio.busy else { return }
                let x = value.startLocation.x
                if drag == nil {
                    origin = clip.selection.start
                    if abs(x-left) <= 8 || abs(x-right) <= 8 {
                        drag = abs(x-left) < abs(x-right) ? .first : .last
                    } else if value.startLocation.y < 14 && x > left && x < right { drag = .move }
                    else { drag = .seek }
                    if drag != .seek { studio.stop() }
                }
                let time = (value.location.x-7)/factor+range.start
                switch drag {
                case .first: studio.clips[lane]?.move(time,left:true)
                case .last: studio.clips[lane]?.move(time,left:false)
                case .move: studio.clips[lane]?.place(origin+value.translation.width/factor)
                default: studio.seek(lane,to:time)
                }
            }.onEnded { _ in drag = nil })
            .help("单击或拖动定位，拖动两端手柄调整选区，拖动上沿平移选区")
        }
    }
}

struct WavePanel: View {
    @ObservedObject var studio: Studio
    let lane: Lane
    let height: CGFloat
    @State private var exact = false
    var accent: Color { lane == .comparison || lane == .emotion ? .indigo : .studio }
    var body: some View {
        if let clip = studio.clips[lane] {
            let isPlaying = studio.playingLane == lane
            VStack(spacing:8) {
                WaveBars(studio:studio,clip:clip,lane:lane,accent:accent).frame(height:height)
                HStack {
                    Text(seconds(isPlaying ? studio.playingTime : clip.cursor))
                    Text("/ " + seconds(clip.duration)).foregroundStyle(.secondary)
                    Spacer()
                    Button { exact.toggle() } label: {
                        Text(String(format:"选区 %.2f 秒",clip.selection.duration))
                        Image(systemName:"chevron.down")
                    }.buttonStyle(.plain).foregroundStyle(accent)
                    .popover(isPresented:$exact) { RangeEditor(studio:studio,lane:lane,clip:clip) }
                }.font(.caption.monospacedDigit())
                HStack(spacing:8) {
                    Button { studio.listen(lane,selected:false) } label: {
                        Image(systemName:isPlaying ? "stop.fill" : "play.fill")
                            .frame(width:29,height:29).foregroundStyle(.white).background(accent,in:Circle())
                    }.buttonStyle(.plain).help(isPlaying ? "停止" : "从定位处播放")
                    Button("试听选区") { studio.listen(lane,selected:true) }.disabled(isPlaying)
                    Button { studio.stop(); studio.clips[lane]?.crop() } label: { Image(systemName:"crop") }
                        .help("非破坏性裁剪到选区")
                    Button { studio.stop(); studio.clips[lane]?.reset() } label: { Image(systemName:"arrow.counterclockwise") }
                        .help("恢复原始范围")
                    Spacer(minLength:0)
                    Menu {
                        if clip.isReference { Button("导出当前范围 WAV…") { studio.export(lane,selected:false) } }
                        Button("导出选区 WAV…") { studio.export(lane,selected:true) }
                        if clip.isReference {
                            Button("移除参考",role:.destructive) { studio.clear(lane) }
                        }
                    } label: { Image(systemName:"square.and.arrow.up") }.fixedSize().help("导出音频")
                }.controlSize(.small)
            }
        }
    }
}

struct RangeEditor: View {
    @ObservedObject var studio: Studio
    let lane: Lane
    @Environment(\.dismiss) var dismiss
    @State private var range: Span
    let clip: Clip
    init(studio: Studio,lane: Lane,clip: Clip) {
        self.studio = studio; self.lane = lane; self.clip = clip
        _range = State(initialValue:clip.selection)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("精确选区 · 秒").font(.headline)
            LabeledContent("起点") { TextField("秒",value:$range.start,format:.number.precision(.fractionLength(0...3))) }
            LabeledContent("终点") { TextField("秒",value:$range.end,format:.number.precision(.fractionLength(0...3))) }
            Text(clip.isReference ? "起止间隔为 1–15 秒" : "原件始终保留").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("从定位开始") {
                    let start = min(clip.cursor,clip.duration-clip.minSpan)
                    range = Span(start:start,end:min(clip.duration,start+clip.selection.duration))
                }
                Spacer()
                Button("应用") {
                    studio.stop()
                    studio.clips[lane]?.viewport = clip.entire
                    studio.clips[lane]?.selection = range
                    studio.clips[lane]?.cursor = range.start
                    dismiss()
                }.disabled(!range.fits(clip.duration) || (clip.isReference ? !range.referenceOK : range.duration < clip.minSpan))
            }
        }.textFieldStyle(.roundedBorder).frame(width:225).padding(18)
    }
}

struct SourcePanel: View {
    @ObservedObject var studio: Studio
    @ObservedObject var recorder: Recorder
    let lane: Lane
    @State private var targeted = false
    @State private var save = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if recorder.active == lane {
                HStack {
                    Image(systemName:"record.circle.fill").foregroundStyle(.red)
                    Text(recorder.waiting ? "等待授权" : seconds(recorder.seconds)).monospacedDigit()
                    Spacer()
                    Button("停止") { recorder.stop() }.disabled(recorder.waiting)
                    Button("取消") { recorder.cancel() }
                }.frame(height:84)
            } else if studio.loading.contains(lane) {
                ProgressView("读取波形…").frame(maxWidth:.infinity,minHeight:85)
            } else {
                if let clip = studio.clips[lane] {
                    HStack {
                        Image(systemName:"waveform").foregroundStyle(Color.studio)
                        Text(clip.url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(clip.url.path)
                        Spacer()
                        Button("替换") { studio.choose(emotion:lane == .emotion) }.buttonStyle(.link)
                    }
                    WavePanel(studio:studio,lane:lane,height:66)
                    if lane == .voice {
                        Button("存入音色库",systemImage:"bookmark") { save = true }
                            .buttonStyle(.link).popover(isPresented:$save) { SaveVoice(studio:studio,clip:clip) }
                    }
                } else {
                    Button { studio.choose(emotion:lane == .emotion) } label: {
                        VStack(spacing:7) {
                            Image(systemName:"waveform.badge.plus").font(.system(size:25,weight:.medium)).foregroundStyle(Color.studio)
                            Text("选择或拖入音频").fontWeight(.medium)
                            Text("自动选取前 15 秒，可调整范围").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,minHeight:108)
                        .background(Color.studio.opacity(targeted ? 0.14 : 0.045),in:RoundedRectangle(cornerRadius:10))
                        .overlay(RoundedRectangle(cornerRadius:10).stroke(Color.studio.opacity(0.48),style:StrokeStyle(lineWidth:1,dash:[5,4])))
                    }.buttonStyle(.plain)
                }
                if let issue = studio.issues[lane] { Text(issue).font(.caption).foregroundStyle(.red) }
                HStack {
                    Button("录制",systemImage:"mic") { studio.record(lane) }
                        .help("主动点击后才请求麦克风，最长 15 秒")
                    Spacer()
                    if lane == .voice {
                        Button("音色库",systemImage:"person.2") { studio.drawer = .voices }
                    }
                }.buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        }
        .padding(2).overlay(RoundedRectangle(cornerRadius:10).stroke(targeted ? Color.studio : .clear,lineWidth:2))
        .dropDestination(for:URL.self) { urls,_ in
            guard !studio.busy, recorder.active == nil, urls.count == 1,let url = urls.first,url.isFileURL else { return false }
            studio.load(url,into:lane)
            return true
        } isTargeted: { targeted = $0 }
    }
}
