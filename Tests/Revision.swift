import Foundation
import AVFoundation

// Encoded fixtures use a temporary example as the only source. No input device
// is opened, and the fake deliberately traps on invalid currentTime reads.
private final class FakeRecorder: RecordingDevice {
    let url: URL
    var isRecording = false
    weak var delegate: AVAudioRecorderDelegate?
    var currentTime: TimeInterval { precondition(isRecording); return 0.4 }
    init(url: URL) { self.url = url }
    func record(forDuration duration: TimeInterval) -> Bool { isRecording = duration == 15; return isRecording }
    func stop() { isRecording = false }
}

extension Lifecycle {
    static func fixture(_ url: URL, rate: Double, seconds: Double) throws {
        let f = try AVAudioFile(forReading:example)
        let b = AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(f.length))!
        try f.read(into:b)
        let settings: [String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:rate,
            AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16]
        let out = try AVAudioFile(forWriting:url,settings:settings)
        let frames = AVAudioFrameCount((seconds*rate).rounded())
        let pcm = AVAudioPCMBuffer(pcmFormat:out.processingFormat,frameCapacity:frames)!
        pcm.frameLength = frames
        let target = pcm.floatChannelData![0], source = b.floatChannelData![0]
        for i in 0..<Int(frames) { target[i] = source[i % Int(b.frameLength)] }
        try out.write(from:pcm)
    }

    static func boundaryFrames(_ root: URL) throws {
        for (rate,a,b) in [(44100.0,16460.5,7.5),(48000.0,16396.5,13.5)] {
            let source = root.appendingPathComponent("source-\(rate).wav")
            try fixture(source,rate:rate,seconds:17.35)
            let original = try Stamp(source)
            for (start,len) in [(a/rate,1.0),(b/rate,15.0),(16.35,1.0),(2.35,15.0)] {
                let span = Span(start:start,end:start+len)
                let target = root.appendingPathComponent(UUID().uuidString+".wav")
                try AudioFiles.write(source,span:span,to:target,reference:true,expected:original)
                let result = try AVAudioFile(forReading:target)
                precondition(result.length == Int64(rate*len) && result.fileFormat.sampleRate == rate)
                print("PASS ·",Int(rate),"Hz",start > 1 ? "贴尾" : "半帧",Int(len),"秒",result.length,"帧")
            }
            for span in [Span(start:0,end:1-1e-7),Span(start:0,end:15+1e-7),Span(start:16.36,end:17.36)] {
                let target = root.appendingPathComponent(UUID().uuidString+".wav")
                do {
                    try AudioFiles.write(source,span:span,to:target,reference:true,expected:original)
                    fatalError("未拒绝非法时长")
                } catch is Failure {}
                precondition(!FileManager.default.fileExists(atPath:target.path))
            }
        }
        print("PASS · 拒绝 0.9999999 秒、15.0000001 秒与越过源尾的选区")
    }

    @MainActor static func recording() async throws {
        var recorderDevice: FakeRecorder?
        var length = 0.5
        let recorder = Recorder(authorize:{ true },makeDevice:{ url in
            try fixture(url,rate:44100,seconds:length)
            let r = FakeRecorder(url:url)
            recorderDevice = r
            return r
        })
        defer { recorder.close() }
        var callbacks = [Bool]()
        func begin(_ seconds: Double) async throws -> FakeRecorder {
            length = seconds
            recorderDevice = nil
            recorder.request(.voice) { result in
                if case .success = result { callbacks.append(true) } else { callbacks.append(false) }
            }
            try await wait { recorderDevice != nil && recorderDevice!.isRecording }
            return recorderDevice!
        }
        for (seconds,mode,ok) in [(0.5,"手动",false),(1.0,"手动",true),(2.0,"延迟",true),
                                  (15.0,"自动",true),(2.0,"缺失",true),(1.0,"手动缺失",true),(2.0,"编码错误",false)] {
            let before = callbacks.count
            let r = try await begin(seconds)
            if mode.hasPrefix("手动") { recorder.stop(); recorder.stop() } else { r.stop() }
            if mode == "延迟" { try await Task.sleep(for:.milliseconds(350)) }
            if !mode.contains("缺失") { recorder.completed(r,success:mode != "编码错误") }
            try await wait(4) { recorder.active == nil }
            recorder.completed(r,success:false)
            recorder.completed(r,success:true)
            precondition(callbacks.count == before+1 && callbacks.last == ok)
            if ok { precondition(FileManager.default.fileExists(atPath:r.url.path)) }
            print("PASS · 录音模拟",seconds,"秒",mode,ok ? "保留" : "拒绝")
        }
        let unreadable = try await begin(2)
        unreadable.stop()
        try Data([0]).write(to:unreadable.url)
        recorder.completed(unreadable,success:true)
        try await wait { recorder.active == nil }
        precondition(callbacks.last == false)
        print("PASS · 模拟成功回调但文件损坏，拒绝载入")
        let before = callbacks.count
        let cancelled = try await begin(2)
        recorder.stop()
        recorder.cancel()
        recorder.completed(cancelled,success:true)
        let quitting = try await begin(1)
        recorder.completed(cancelled,success:false)
        precondition(recorder.active == .voice)
        recorder.close()
        recorder.completed(quitting,success:true)
        let denied = Recorder(authorize:{ false },makeDevice:{ _ in fatalError("拒绝后启动设备") })
        denied.request(.emotion) { if case .failure = $0 { callbacks.append(false) } }
        try await wait { denied.active == nil }
        try await Task.sleep(for:.milliseconds(550))
        precondition(callbacks.count == before+1 && callbacks.last == false && !FileManager.default.fileExists(atPath:recorder.folder.path))
        print("PASS · 模拟取消、迟到和重复回调、跨会话隔离、退出清理及拒绝授权")
    }

    // Runs only inside the isolated test executable, never in the product.
    static func revisionChild(_ job: Job, line:(String)->Void) throws -> Bool {
        if job.output == nil || ["校验期间取消","先失败再取消"].contains(job.script) {
            line(Stage.verifying)
            if job.model.lastPathComponent == "slow" || job.output != nil {
                if job.script == "先失败再取消" { line(Stage.failed) }
                line("等待校验")
                sleep(5)
                exit(1)
            }
            line(Stage.verified)
            line("已校验")
            return true
        }
        guard job.script == "已截取参考" else { return false }
        let output = job.output!
        let dir = output.deletingLastPathComponent()
        line(Stage.verifying)
        line(Stage.verified)
        try AudioFiles.write(job.voice!,span:job.voiceSpan!,to:output,reference:true,expected:job.voiceStamp!)
        try AudioFiles.write(job.reference!,span:job.emotionSpan!,to:dir.appendingPathComponent("style.wav"),
                             reference:true,expected:job.emotionStamp!)
        line("快照已读取")
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath:dir.appendingPathComponent("release").path) { line("完成"); return true }
            usleep(15000)
        }
        throw Failure("未收到测试信号")
    }

    @MainActor static func revision(_ parent: URL,defaults: UserDefaults) async throws {
        let root = parent.appendingPathComponent("Revision")
        let fm = FileManager.default
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        try boundaryFrames(root)
        try await recording()
        let store = Vault(root:root.appendingPathComponent("library"))
        let app = Studio(defaults:defaults,vault:store)
        defer { app.close {} }
        let v = root.appendingPathComponent("voice.wav"), e = root.appendingPathComponent("emotion.wav")
        let other = example.deletingLastPathComponent().appendingPathComponent("voice_02.wav")
        let selection = Span(start:0.1,end:1.2)
        func prepare() async throws {
            for file in [v,e] {
                if fm.fileExists(atPath:file.path) { try fm.removeItem(at:file) }
                try fm.copyItem(at:example,to:file)
            }
            app.mode = 1
            app.load(v,into:.voice,selection:selection)
            app.load(e,into:.emotion,selection:selection)
            try await wait { app.loading.isEmpty }
            precondition(app.voice == v && app.reference == e && !app.failed)
        }
        func cancelCheck(_ expect: ModelState) async throws {
            try await wait { app.status == "等待校验" }
            let work = app.work!
            app.cancel()
            try await wait { !app.busy }
            precondition(app.modelState == expect && !fm.fileExists(atPath:work.path))
        }
        try await prepare()
        app.autoHistory = false
        app.model = root.appendingPathComponent("slow")
        app.start(checkOnly:true)
        try await cancelCheck(.pending)
        app.select(root)
        try await wait { !app.busy }
        precondition(app.checked)
        app.script = "成品"
        app.start()
        try await wait { !app.busy && app.loading.isEmpty }
        let old = app.output!
        app.script = "校验期间取消"
        app.start()
        try await cancelCheck(.valid)
        precondition(app.generationIssue == nil && old == app.output)
        app.script = "直接重试"
        app.start()
        try await wait { !app.busy && app.loading.isEmpty }
        precondition(app.checked && !app.failed && old != app.output)
        app.script = "先失败再取消"
        app.start()
        try await cancelCheck(.invalid)
        app.select(root)
        try await wait { !app.busy }
        app.select(root.appendingPathComponent("slow"))
        try await cancelCheck(.pending)
        app.select(root)
        try await wait { !app.busy }
        print("PASS · 首次与切换校验取消仍待校验，普通生成取消保旧成品可直接重试，明确失败后取消仍无效")

        for (enabled,replaced) in [(true,Lane.voice),(true,.emotion),(false,.voice)] {
            try await prepare()
            app.autoHistory = enabled
            app.script = "已截取参考"
            let captured = try Stamp(v), style = try Stamp(e)
            let count = app.history.count
            app.start()
            try await wait { app.status == "快照已读取" }
            let changed = replaced == .voice ? v : e
            let deleted = replaced == .voice ? e : v
            let previous = replaced == .voice ? captured : style
            _ = try changed.resourceValues(forKeys:[.fileSizeKey,.contentModificationDateKey])
            try fm.removeItem(at:changed)
            try fm.copyItem(at:other,to:changed)
            precondition(!previous.matches(changed) && app.clips[replaced]?.current == false)
            do {
                try AudioFiles.write(changed,span:selection,to:root.appendingPathComponent("must-fail.wav"),reference:true,expected:previous)
                fatalError("错误地读取了替换文件")
            } catch is Failure {}
            try fm.removeItem(at:deleted)
            try Data().write(to:app.work!.appendingPathComponent("release"))
            try await wait { !app.busy && app.loading.isEmpty }
            precondition(app.output != nil && app.history.count == count + (enabled ? 1 : 0))
            precondition(app.issues[.voice] != nil && app.issues[.emotion] != nil)
            if enabled {
                let item = app.history[0]
                precondition(item.voiceStamp == captured && item.emotionStamp == style && item.missingVoice && item.missingEmotion)
                precondition(item.job?.voiceSpan == selection && item.job?.emotionSpan == selection)
                app.restore(item)
                try await wait { app.loading.isEmpty }
                precondition(app.failed && app.generationIssue != nil && app.voice == nil && app.reference == nil)
            }
        }
        print("PASS · 双通道同一事件循环替换、裁剪前拒绝变更、读后删除仍存成品、恢复禁止换声、关闭历史不新增")

        try await prepare()
        let saved = try await store.saveResult(app.snapshot(app.output!),privateSources:[])
        let json = try JSONSerialization.jsonObject(with:JSONEncoder().encode(saved)) as! [String:Any]
        var legacy = json
        var legacyJob = legacy["job"] as! [String:Any]
        for key in ["voiceStamp","emotionStamp"] {
            var legacyStamp = legacy[key] as! [String:Any]
            legacyStamp.removeValue(forKey:"identity")
            legacy[key] = legacyStamp
            legacyJob.removeValue(forKey:key)
        }
        legacy["job"] = legacyJob
        let restored = try JSONDecoder().decode(Entry.self,from:JSONSerialization.data(withJSONObject:legacy))
        app.restore(restored)
        try await wait { app.loading.isEmpty }
        precondition(!app.failed && app.voice != nil && app.reference != nil)
        for lane in [Lane.emotion,Lane.voice] {
            let missing = lane == .voice ? v : e
            let backup = root.appendingPathComponent("backup.wav")
            try fm.moveItem(at:missing,to:backup)
            app.restore(restored)
            try await wait { app.loading.isEmpty }
            precondition(app.failed && app.status.contains(lane == .emotion ? "情绪参考" : "参考音色"))
            precondition(app.generationIssue != nil && app.diagnostics.last != "参考已载入")
            if lane == .emotion {
                app.mode = 0
                precondition(!app.failed && app.generationIssue == nil && !app.status.contains("失效"))
                app.mode = 1
                precondition(app.failed)
            }
            try fm.moveItem(at:backup,to:missing)
            app.load(missing,into:lane,selection:selection)
            try await wait { app.loading.isEmpty }
            precondition(!app.failed && app.generationIssue == nil && app.status == "参考已载入")
        }
        print("PASS · 旧版记录兼容、单通道缺失两种顺序、切换隐藏情绪清除警告、重新指定后恢复")
        let dest = root.appendingPathComponent("export.wav")
        await app.exportHistory(store.audio(saved),to:dest)
        precondition(app.libraryNotice == LibraryNotice(message:"已导出 WAV",error:false))
        let bytes = try Data(contentsOf:dest)
        await app.exportHistory(store.audio(saved),to:dest)
        let preserved = try Data(contentsOf:dest)
        precondition(app.libraryNotice?.error == true && app.libraryNotice?.message.contains("未覆盖") == true && preserved == bytes)
        await app.exportHistory(store.audio(saved),to:nil)
        precondition(app.libraryNotice == nil)
        await app.removeFromLibrary(saved)
        precondition(app.libraryNotice?.error == false)
        await app.removeFromLibrary(saved)
        precondition(app.libraryNotice?.error == true)
        print("PASS · 历史面板导出成功、重名拒绝且旧文件不变、取消不显示成功、移除失败可见")
    }
}
