import Foundation
import Darwin
import CryptoKit
import AVFoundation

@main enum Lifecycle {
    static let example = URL(fileURLWithPath:ProcessInfo.processInfo.environment["INDEXTTS_TEST_EXAMPLES"]!).appendingPathComponent("voice_01.wav")
    static func child(_ path: String) throws {
        let job = try JSONDecoder().decode(Job.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        func line(_ s: String) { FileHandle.standardOutput.write(Data((s+"\n").utf8)) }
        if try revisionChild(job,line:line) { return }
        if job.script == "音频错误" { line("失败 · 音频错误"); exit(1) }
        line(Stage.verifying)
        if job.script == "模型错误" {
            line(Stage.failed)
            line("失败 · 任意文案")
            exit(1)
        }
        if job.script != "资源" { line(Stage.verified) }
        switch job.script {
        case "阻塞":
            signal(SIGTERM,SIG_IGN)
            line("拒绝退出 \(getpid())")
            sleep(12)
            exit(9)
        case "崩溃":
            FileHandle.standardError.write(Data(repeating:65,count:1024*1024))
            FileHandle.standardError.write(Data("Metal failed /tmp/PRIVATE/SECRET.wav 稿件隐私".utf8))
            exit(42)
        case "资源":
            FileHandle.standardError.write(Data("metallib missing".utf8))
            exit(43)
        case "重试":
            do {
                _ = try Synthesis.join(parts:["稿"],gapFrames:2,seed:3,progress:line) { _,_ in [] }
            } catch {
                line("失败 · " + error.localizedDescription)
                exit(1)
            }
        default:
            // Test-only stand-in for a completed file transfer, never shipped.
            try FileManager.default.copyItem(at:example,to:job.output!)
            line("完成")
        }
    }

    @MainActor static func wait(_ seconds: Double = 8, _ predicate: () -> Bool) async throws {
        let clock = ContinuousClock(), end = clock.now + .seconds(seconds)
        while !predicate() {
            if clock.now >= end { throw Failure("等待测试超时") }
            try await Task.sleep(for:.milliseconds(30))
        }
    }

    static func longSource(_ url: URL) throws {
        let input = try AVAudioFile(forReading:example)
        let out = try AVAudioFile(forWriting:url,settings:input.fileFormat.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:AVAudioFrameCount(input.length))!
        try input.read(into:buffer)
        for _ in 0..<8 { try out.write(from:buffer) }
    }

    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "--job" { try child(args[2]); return }
        if args.count == 4 && args[1] == "--reopen" {
            try await reopen(URL(fileURLWithPath:args[2]),suite:args[3])
            return
        }
        let real = args.count == 2
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = Vault(root:root.appendingPathComponent("TestLibrary"))
        let app = Studio(executable:real ? URL(fileURLWithPath:args[1]) : Bundle.main.executableURL!,defaults:defaults,vault:store)
        let source = root.appendingPathComponent("长参考.wav")
        try longSource(source)
        let hash = try SHA256.hash(data:Data(contentsOf:source))
        app.load(example,into:.voice)
        app.load(source,into:.voice,selection:Span(start:1.25,end:6.25))
        try await wait { app.loading.isEmpty }
        guard let voice = app.clips[.voice] else { throw Failure(app.status) }
        precondition(voice.duration > 15 && voice.url == source && voice.selection.duration == 5 && voice.peaks.max()! > 0)
        var edited = voice
        edited.crop()
        precondition(edited.viewport == voice.selection)
        edited.reset()
        precondition(edited.viewport == voice.entire && edited.selection.duration == 15)
        let selected = root.appendingPathComponent("5s.wav")
        try AudioFiles.export(voice,range:voice.selection,to:selected)
        let five = try AVAudioFile(forReading:selected)
        precondition(Double(five.length) / five.fileFormat.sampleRate == 5)
        app.settings = Parameters(temperature:0.76,topK:27,topP:0.85,repetitionPenalty:9,maxTextTokensPerSegment:64)
        app.mode = 2
        app.levels = [0.35,0,0,0,0,0,0,0.2]
        app.strength = 0.7
        app.randomEmotion = true
        app.seedText = "478"
        app.gap = 180
        app.autoHistory = real
        print("PASS · 快速替换、波形、恢复与选区导出，源时长",voice.duration,"秒，选区",voice.selection.duration)
        let export = root.appendingPathComponent("导出.wav")
        func start(_ text: String) { app.script = text; app.start() }
        start("！……")
        precondition(!app.busy && app.failed && app.modelState == .pending)
        start(String(repeating:"甲",count:12001))
        precondition(!app.busy && app.failed)
        start("你好，欢迎收听。")
        try await wait(real ? 150 : 8) { !app.busy }
        guard let first = app.output, app.checked, !app.failed else { throw Failure(app.status) }
        let bytes = try Data(contentsOf:first)
        if real {
            print(app.status)
            try await wait { app.loading.isEmpty }
            guard let completed = app.clips[.result], let record = app.history.first, let job = record.job else { throw Failure("波形或记录无效") }
            precondition(job.options == app.settings && job.seed == 478 && job.emotionRows == Mix.rows(seed:478) && job.voiceSpan == voice.selection)
            print("PASS · 历史快照，实际参数",job.options,"词元",app.diagnostics.filter{$0.hasPrefix("词元")})
            precondition(app.diagnostics.contains("词元 14 · 上限 64"))
            precondition(app.diagnostics.contains("采样 T=0.76 K=27 P=0.85 R=9.0 gap=180 steps=25 mel=1050"))
            precondition(app.diagnostics.contains(where:{ $0.contains("扩散 25 / 25") }))
            precondition(app.diagnostics.contains("八维情绪融合 · 原声保留 62%") || app.diagnostics.contains("八维情绪融合 · 原声保留 61%"))
            print(app.diagnostics.filter { $0.contains("扩散 25") || $0.contains("采样 T") || $0.contains("八维") }, "行号",job.emotionRows!)
            app.clips[.result]?.selection = Span(start:0.2,end:0.7)
            app.listen(.result,selected:true,muted:true)
            try await wait { app.player?.isPlaying == true }
            guard app.playing == first else { throw Failure(app.status) }
            try await Task.sleep(for:.milliseconds(180))
            precondition(app.playing == first)
            precondition(app.playingTime >= 0.2 && app.playingTime < 0.7)
            app.seek(.result,to:0.5)
            try await wait { app.playing == nil }
            await app.export(completed,selected:false,to:export)
            let copy = try Data(contentsOf:export)
            precondition(copy == bytes && !app.failed)
            let wav = try AVAudioFile(forReading:export)
            precondition(wav.length > 8000 && wav.fileFormat.sampleRate == 22050)
            let audio = AVAudioPCMBuffer(pcmFormat:wav.processingFormat,frameCapacity:AVAudioFrameCount(wav.length))!
            try wav.read(into:audio)
            let pcm = Array(UnsafeBufferPointer(start:audio.floatChannelData![0], count:Int(audio.frameLength)))
            let rms = sqrt(pcm.reduce(Float.zero) { $0+$1*$1 }/Float(pcm.count))
            precondition(rms > 0.001 && rms < 0.8 && wav.fileFormat.channelCount == 1)
            print("RMS",rms,"peak",pcm.map(abs).max()!)
            print("PASS · 真实生成、播放器自身零音量播放和停止、临时目录导出逐字节相同，帧数",wav.length)
        }
        let postHash = try SHA256.hash(data:Data(contentsOf:source))
        precondition(hash == postHash)
        print("PASS · 源 SHA-256 未变",hash)
        start(real ? "早上好。" : "阻塞")
        try await wait(30) { app.status.hasPrefix(real ? "加载" : "拒绝退出") || !app.busy }
        guard app.busy, let work = app.work else { throw Failure(app.status) }
        let childPID = Int32(app.status.split(separator:" ").last ?? "")
        let clock = ContinuousClock(), begin = clock.now
        app.cancel()
        try await wait { !app.busy }
        let elapsed = clock.now - begin
        precondition(elapsed < .seconds(6) && app.output == first && app.status == "已取消")
        precondition(!FileManager.default.fileExists(atPath:work.path))
        let saved = try Data(contentsOf:first)
        precondition(saved == bytes)
        if real {
            precondition(app.checked && app.generationIssue == nil && app.diagnostics.contains("校验 config.json"))
            print("PASS · 真实任务完整校验后加载中取消，保留已校验状态，可直接再试")
        } else {
            precondition(elapsed >= .seconds(2) && kill(childPID!,0) == -1 && errno == ESRCH)
        }
        print("PASS · 取消后进程已回收，工作目录清理，前次结果完整",elapsed)
        if !real {
            for (name,state) in [("音频错误",ModelState.valid),("重试",.valid),("模型错误",.invalid),("资源",.invalid),("崩溃",.valid)] {
                start(name)
                try await wait { !app.busy }
                print(name,app.modelState.rawValue,app.status)
                precondition(app.failed && app.output == first && app.modelState == state)
                if name == "崩溃" {
                    precondition(app.status.contains("42") && app.status.contains("Metal") &&
                                 !app.status.contains("PRIVATE") && !app.status.contains("隐私"))
                }
            }
            start("下一次")
            try await wait { !app.busy }
            precondition(!app.failed && app.output != first && !FileManager.default.fileExists(atPath:first.path))
            start("阻塞")
            try await wait { app.status.hasPrefix("拒绝退出") }
        }
        let last = app.output!, lastWork = app.work
        var closed = false
        app.close { closed = true }
        if let lastWork { precondition(!closed && FileManager.default.fileExists(atPath:lastWork.path)) }
        try await wait { closed }
        if let lastWork { precondition(!FileManager.default.fileExists(atPath:lastWork.path)) }
        precondition(!FileManager.default.fileExists(atPath:last.path))
        print("PASS · 退出清理")
        if !real {
            try await storage(root,defaults:defaults,suite:suite)
            try await revision(root,defaults:defaults)
        }
    }
}
