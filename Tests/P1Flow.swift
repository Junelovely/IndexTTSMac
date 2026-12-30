import Foundation
import AVFoundation
import CryptoKit
import Darwin

@main enum P1Flow {
    static let fm = FileManager.default
    static let text = ["早上好。","请进。","今天晴。","出发吧。","早上好。","路上好。","慢慢走。","回家吧。","晚安。","早上好。"].joined(separator:"\n")

    static func make(_ url: URL, id: UInt8) throws {
        var bytes = WaveJoin.header(22050)
        bytes.append(Data(repeating:id,count:44100))
        try bytes.write(to:url,options:.withoutOverwriting)
    }

    static func child(_ path:String) throws {
        let job = try JSONDecoder().decode(Job.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        try job.validate()
        let r = job.series!, dest = job.output!, shelf = try r.shelf(for:dest)
        func send(_ line:String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        send(Stage.verifying)
        send(Stage.verified)
        let id = r.id.uuidString
        let count = r.dialogue?.count ?? 3
        if r.inline == true {
            let parts = (0..<count).map { Segment(text:"稿",pieces:["稿"],line:$0+1) }
            try JSONEncoder().encode(parts).write(to:shelf.appendingPathComponent("plan.json"))
            send("@plan \(id) \(count) plan.json")
        }
        var files = [WavePart]()
        for i in 0..<count {
            send("@begin \(id) \(i)")
            if i==1 && job.script=="协议" { send("@ready \(id) 1 ../1.wav 479"); sleep(4); exit(1) }
            if i==1 && job.script=="失败" { send("失败 · 人工中止"); exit(3) }
            if i==1 && job.script=="跳过" { send("@skip \(id) 1 tokens"); continue }
            let url = shelf.appendingPathComponent("\(i).wav")
            try make(url,id:UInt8(i+1))
            files.append(WavePart(file:url,stamp:try Stamp(url)))
            send("@ready \(UUID()) \(i) \(i).wav \(478+i)")
            send("@ready \(id) \(i) \(i).wav \(478+i)")
            if i==0 { usleep(job.script=="等待" ? 3300000 : 600000) }
        }
        if r.inline == true { _ = try WaveJoin.assemble(files,gap:job.gap,output:dest) }
    }

    @MainActor static func wait(_ seconds:Double = 10,_ check:()->Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime+seconds
        while !check() {
            if ProcessInfo.processInfo.systemUptime>deadline { throw Failure("测试等待超时") }
            try await Task.sleep(for:.milliseconds(8))
        }
    }

    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        if args.count==3 && args[1]=="--job" { try child(args[2]); return }
        let real = args.count==3
        let root = URL(fileURLWithPath:args[1]).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:root) }
        let domain = UUID().uuidString, voice = root.appendingPathComponent("voice.wav")
        let prefs = UserDefaults(suiteName:domain)!
        defer { prefs.removePersistentDomain(forName:domain) }
        if real { try fm.copyItem(at:URL(fileURLWithPath:args[2]),to:voice) }
        else { try make(voice,id:8) }
        let app = Studio(executable:real ? URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app/Contents/MacOS/IndexTTSMac") : Bundle.main.executableURL!,defaults:prefs,vault:Vault(root:root.appendingPathComponent("vault")))
        defer { app.stop(); app.cancel() }
        app.acceptPreflight()
        app.load(voice,into:.voice,selection:Span(start:0,end:real ? 5 : 1))
        try await wait { app.voice != nil }
        app.seedText = "478"
        app.autoHistory = true
        app.script = real ? text : "完成"
        let start = ProcessInfo.processInfo.systemUptime
        func ms() -> Int { Int((ProcessInfo.processInfo.systemUptime-start)*1000) }
        app.start()
        try await wait(35) { app.inlineRun?.takes[0] != nil || !app.busy }
        let ready = ms()
        precondition(app.busy && app.playing == nil && app.inlineRun?.takes[0]?.valid == true)
        app.audition(0,continuous:false,muted:true)
        try await wait { app.player?.isPlaying == true && app.playingTime>0 }
        let play = ms()
        precondition(app.player?.volume == 0)
        if real { precondition(app.busy) }
        try await wait(95) { !app.busy && app.clips[.result] != nil }
        let total = ms()
        let first = app.output!
        let data = try Data(contentsOf:first).dropFirst(44)
        print("PASS ordinary ready_ms",ready,"player_clock_ms",play,"finish_with_history_ms",total,"frames",data.count/2,"pcm",SHA256.hash(data:data))
        precondition(app.checked && app.inlineRun?.complete == true && app.history.count==1)
        if real { precondition(app.inlineRun?.count==10 && data.count/2==297355) }
        app.stop()
        let broken = root.appendingPathComponent("invalid.wav")
        if !real {
            try Data("invalid".utf8).write(to:broken)
            app.audition(0,continuous:true,muted:true)
            try await wait { app.gapTask != nil }
            precondition(app.inlineRun?.takes[1] != nil && app.continuationMessage=="段间停顿 · 220 ms")
            let gap = app.gapTask
            app.stop()
            await gap?.value
            try await Task.sleep(for:.milliseconds(300))
            precondition(app.playing==nil && app.following==nil && app.continuationMessage==nil && app.listenIndex==0)
            app.finishSegment(0)
            let switched = app.gapTask
            app.drawer = .series
            await switched?.value
            precondition(app.gapTask==nil && app.following==nil && app.playing==nil)
            app.drawer = nil
            print("PASS ready next segment shows gap, stopping or switching during gap never resumes")

            app.script = "播放异常"
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.enqueue(broken,lane:nil,range:nil,muted:true,continuing:0)
            try await wait { app.playbackIssue != nil }
            precondition(app.busy && !app.failed && app.following==nil && app.playbackIssue!.contains("接续试听失败"))
            try await wait { !app.busy }
            precondition(app.output != first && !app.editorFeedback.error && app.status.contains("已存入历史"))
            precondition(app.playbackIssue != nil && app.diagnostics.contains(app.playbackIssue!))
            app.play(broken,muted:true)
            let stopped = app.playTask
            app.stop()
            await stopped?.value
            precondition(app.playbackIssue==nil)
            app.play(broken,muted:true)
            let replaced = app.playTask
            app.audition(1,continuous:false,muted:true)
            await replaced?.value
            try await wait { app.player?.isPlaying==true }
            precondition(app.playbackIssue==nil && !app.failed && app.player?.volume==0)
            app.stop()
            print("PASS actual AVAudioPlayer error during generation, success with history stays neutral, stale stop/switch ignored")
            app.script = "等待"
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.audition(0,continuous:true,muted:true)
            try await wait { app.gapTask != nil }
            precondition(app.continuationMessage=="段间停顿 · 220 ms")
            try await wait { app.following==1 && app.playing==nil && app.gapTask==nil }
            precondition(app.continuationMessage?.contains("缓冲中 · 等待第 2 段")==true)
            app.stop()
            try await wait { !app.busy }
            precondition(app.playing==nil && app.following==nil && app.output != first)
            app.audition(0,continuous:true,muted:true)
            try await wait { app.following==1 && app.player?.isPlaying==true }
            precondition(app.listenIndex==1 && app.player?.volume==0)
            app.audition(2,continuous:false,muted:true)
            try await wait { app.player?.isPlaying==true }
            precondition(app.following==nil && app.listenIndex==2)
            app.stop()
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.audition(0,continuous:true,muted:true)
            try await wait { app.following==1 && app.gapTask==nil && app.playing==nil }
            try await wait { app.following==1 && app.player?.isPlaying==true && app.listenIndex==1 }
            precondition(app.player?.volume==0)
            try await wait { app.following==nil && !app.busy }
            precondition(app.listenIndex==2 && app.playing==nil)
            print("PASS resume at item 2 after late publication, stops after final item")
            let old = app.output
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.audition(0,continuous:true,muted:true)
            try await wait { app.following==1 && app.gapTask==nil }
            app.cancel()
            try await wait { !app.busy }
            precondition(app.output==old && app.playing==nil && app.following==nil)
            app.script = "失败"
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.play(broken,muted:true)
            try await wait { app.playbackIssue != nil }
            precondition(app.busy && !app.editorFeedback.error)
            try await wait { !app.busy }
            precondition(app.editorFeedback.message=="失败 · 人工中止" && app.editorFeedback.error && app.playbackIssue != nil)
            app.stop()
            precondition(app.playbackIssue==nil && app.failed)
            print("PASS manual playback failure independent of genuine worker failure")
            precondition(app.failed && app.output==old && app.inlineRun?.takes[0]?.valid==true)
            print("PASS stop while buffering, next, manual override, pending cancel, failure preserves A")
        }
        app.script = ""
        app.dialogueText = "只有一条"
        precondition(app.dialogueFeedback.disabled)
        app.dialogueText = "两条\n"+String(repeating:"字",count:121)
        precondition(app.dialogueFeedback.disabled)
        let old = app.output
        let entries = app.history.count
        app.dialogueText = real ? "早上好。\n请进。\n今天晴。\n出发吧。" : "跳过\n另一条\n再次尝试"
        precondition(!app.dialogueFeedback.disabled)
        app.startDialogue()
        try await wait(30) { app.seriesRun?.takes[0] != nil || !app.busy }
        let exported = root.appendingPathComponent("export.wav")
        let take = app.seriesRun!.takes[0]!
        precondition(take.valid)
        if !real {
            app.play(broken,muted:true)
            try await wait { app.playbackIssue != nil }
            precondition(app.busy && !app.dialogueFeedback.error && !app.failed)
        }
        app.hear(take,muted:true)
        try await wait { app.player?.isPlaying == true }
        precondition(app.player?.volume==0)
        if real { precondition(app.busy) }
        await app.copyTake(take,to:exported)
        let saved = try Data(contentsOf:exported)
        await app.copyTake(take,to:exported)
        let again = try Data(contentsOf:exported)
        precondition(saved==again && app.seriesNotice != "已导出 WAV")
        try await wait(60) { !app.busy }
        precondition(app.output==old && app.history.count==entries)
        precondition(app.seriesRun?.takes.count==(real ? 4 : 2))
        if real {
            for i in 0..<4 {
                let item = app.seriesRun!.takes[i]!
                let pcm = try Data(contentsOf:item.url).dropFirst(44)
                print("PASS dialogue item",i,"seed",item.seed,"frames",pcm.count/2,"pcm",SHA256.hash(data:pcm))
            }
        } else {
            let run = app.seriesRun!
            let partial = app.dialogueFeedback.message
            precondition(app.playbackIssue==nil && app.failed && partial=="台词完成 · 2 / 3 条可用")
            app.script = "普通稿件"
            precondition(!app.editorFeedback.disabled && !app.editorFeedback.error && app.editorFeedback.message=="准备就绪")
            precondition(app.dialogueFeedback.error && app.dialogueFeedback.message==partial && app.seriesRun === run)
            precondition(run.takes[0]?.valid==true && run.takes[2]?.valid==true && run.errors[1]=="超出单段词元上限")
            app.startDialogue()
            try await wait { !app.busy }
            precondition(app.editorFeedback.error)
            app.mode = 1
            precondition(app.editorFeedback.message=="请选择情绪参考音频" && app.editorFeedback.disabled)
            app.invalidate(.emotion)
            precondition(app.editorFeedback.error && app.editorFeedback.message.hasPrefix("情绪参考 · "))
            app.mode = 0
            precondition(!app.editorFeedback.error && !app.editorFeedback.disabled && app.dialogueFeedback.message==partial)
            app.startDialogue()
            try await wait { !app.busy }
            app.fail("未能保存历史，请立即导出当前成品")
            precondition(app.dialogueFeedback.message==app.status)
            app.play(broken,muted:true)
            try await wait { app.playbackIssue != nil }
            app.script = "第二次编辑"
            precondition(app.editorFeedback.error && app.editorFeedback.message.hasPrefix("未能保存历史"))
            precondition(app.dialogueFeedback.message==partial && app.seriesRun?.errors[1]=="超出单段词元上限")
            print("PASS batch playback isolated, partial skip then edit/mode change preserves rows and real reference/history issues")
        }
        await app.adopt(2)
        try await wait { app.loading.isEmpty }
        precondition(app.history.count==entries+1 && app.output != old && app.history.first?.job?.seed==480)
        print("PASS batch first play muted, exclusive export, independent status, selected history seed 480")
        if real {
            let selected = app.output
            let selectedCount = app.history.count
            app.mode = 1
            app.load(voice,into:.emotion,selection:Span(start:0,end:5))
            try await wait { app.reference != nil }
            app.settings.maxTextTokensPerSegment = 32
            app.dialogueText = "早上好。\n"+String(repeating:"早上好。",count:10)+"\n请进。"
            app.startDialogue()
            try await wait(45) { !app.busy }
            precondition(app.output==selected && app.history.count==selectedCount && app.failed)
            precondition(app.seriesRun?.takes[0]?.valid==true && app.seriesRun?.takes[2]?.valid==true &&
                         app.seriesRun?.errors[1]=="超出单段词元上限")
            precondition(app.diagnostics.filter { $0.hasSuffix("提取参考情绪") }.count==1)
            for i in [0,2] {
                let wav = try Data(contentsOf:app.seriesRun!.takes[i]!.url)
                print("PASS dual reference item",i,"pcm",SHA256.hash(data:wav.dropFirst(44)))
            }
            print("PASS dual reference encoded once, true token overflow isolated, next item ready, selected A unchanged")
        } else {
            let previous = app.output
            app.dialogueText = "协议\n中止"
            app.startDialogue()
            try await wait { !app.busy }
            precondition(app.failed && app.seriesRun?.protocolError==true && app.seriesRun?.takes.count==1 && app.output==previous)
            app.dialogueText = "等待\n第二条"
            app.startDialogue()
            try await wait { app.seriesRun?.takes[0] != nil }
            app.play(broken,muted:true)
            let pending = app.playTask
            app.cancel()
            await pending?.value
            try await wait { !app.busy }
            precondition(app.playbackIssue==nil && app.status=="已取消" && !app.failed)
            print("PASS cancelled batch ignores pending playback failure")
            precondition(app.seriesRun?.takes[0]?.valid==true && app.output==previous)
            try fm.removeItem(at:voice)
            app.startDialogue()
            precondition(!app.busy && app.voice==nil && app.output==previous)
            print("PASS batch invalid protocol, cancellation, changed source")
        }
        if !real {
            try make(voice,id:8)
            app.load(voice,into:.voice)
            try await wait { app.voice != nil }
            app.script = "等待"
            app.start()
            try await wait { app.inlineRun?.takes[0] != nil }
            app.audition(0,continuous:true,muted:true)
            try await wait { app.following == 1 && app.playing == nil && app.gapTask == nil }
        }
        let shelf = app.seriesRun!.shelf.url
        var closed = false
        app.close { closed=true }
        try await wait { closed }
        precondition(app.output==nil && app.inlineRun==nil && app.seriesRun==nil)
        if !real { try await wait { !fm.fileExists(atPath:shelf.path) } }
        print("PASS private close and cleanup")
    }
}
