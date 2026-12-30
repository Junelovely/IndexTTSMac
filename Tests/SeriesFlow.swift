import Foundation
import AVFoundation

@main enum SeriesFlow {
    static let fm = FileManager.default
    static func make(_ file: URL, _ value: UInt8, frames: Int = 44100) throws {
        var data = WaveJoin.header(frames)
        data.append(Data(repeating:value,count:frames*2))
        try data.write(to:file,options:.withoutOverwriting)
    }
    static func child(_ path: String) throws {
        let job = try JSONDecoder().decode(Job.self,from:Data(contentsOf:URL(fileURLWithPath:path)))
        func send(_ line: String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        send(Stage.verifying); send(Stage.verified)
        guard let r = job.series, let dest = job.output else { return }
        if job.script == "单段失败" { send("失败 · 多情绪试听限一个分段"); exit(9) }
        let base = try r.shelf(for:dest)
        let id = r.id.uuidString
        let plan = [Segment(text:"甲",pieces:["甲"]),Segment(text:"乙",pieces:["乙"],line:2)]
        if !r.variants && r.replacement == nil {
            try JSONEncoder().encode(plan).write(to:base.appendingPathComponent("plan.json"))
            send("@plan \(id) 2 plan.json")
        }
        let range = r.replacement.map { [$0.index] } ?? Array(0..<(r.variants ? r.moods.count : 2))
        if job.script == "强杀" { signal(SIGTERM,SIG_IGN) }
        var files = [WavePart]()
        for i in range {
            send("@begin \(id) \(i)")
            if job.script == "跳过" && i == 1 { send("@skip \(id) 1"); continue }
            let url = base.appendingPathComponent("\(i).wav")
            let seed = r.replacement?.seed ?? (job.seed! &+ UInt64(i))
            try make(url, UInt8(seed%100+1))
            files.append(WavePart(file:url,stamp:try Stamp(url)))
            send(String(repeating:"x",count:8192)+"@skip \(id) \(i)")
            send("@ready \(id) \(i) \(i).wav \(seed+1000)")
            send("@ready \(UUID()) \(i) \(i).wav \(seed)")
            send("@ready \(id) \(i) ../\(i).wav \(seed)")
            send("@ready \(id) \(i+1) \(i+1).wav \(seed)")
            send("@ready \(id) \(i) \(i).wav \(seed)")
            if job.script == "强杀" || job.script == "中断" {
                try Data([1]).write(to:dest.deletingLastPathComponent().appendingPathComponent("pending.part"))
                if job.script == "中断" { exit(9) }
                sleep(9)
            }
            if i == 0 && r.variants { usleep(650000) }
        }
        if !r.variants && r.replacement == nil {
            _ = try WaveJoin.assemble(files,gap:job.gap,output:dest)
        }
    }
    @MainActor static func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(80)
        while !predicate() {
            if ContinuousClock.now > deadline { throw Failure("测试超时") }
            try await Task.sleep(for:.milliseconds(20))
        }
    }
    @MainActor static func variantFeedback(_ app: Studio, input: URL, span: Span) async throws {
        app.start(checkOnly:true)
        try await wait { !app.busy }
        precondition(app.checked)
        func versions() -> Studio.Feedback { app.seriesFeedback(variants:true) }
        func sections() -> Studio.Feedback { app.seriesFeedback(variants:false) }

        // Start with a valid voice and no emotion selection or decoder error.
        let missing = "请选择情绪参考音频"
        let failure = "失败 · 多情绪试听限一个分段"
        app.script = "单段失败"
        precondition(app.mode == 1 && app.voice != nil && app.reference == nil && app.issues[.emotion] == nil)
        precondition(app.editorFeedback.message == missing && !versions().disabled)
        app.drawer = .series
        app.startVariants()
        try await wait { !app.busy }
        app.drawer = nil
        precondition(app.editorFeedback.disabled && !app.editorFeedback.error && app.editorFeedback.message == missing)
        precondition(sections().disabled && sections().message == missing)
        precondition(app.failed && app.status == failure && versions().error && versions().message == failure)
        app.script = "修改稿件"
        precondition(app.editorFeedback.message == missing && !versions().error && versions().message != failure)
        app.load(input,into:.emotion,selection:span)
        try await wait { app.loading.isEmpty }
        precondition(!app.editorFeedback.disabled && app.editorFeedback.message == "参考已载入")
        app.script = "单段失败"
        app.startVariants()
        try await wait { !app.busy }
        precondition(!app.editorFeedback.disabled && app.editorFeedback.message == failure && app.editorFeedback.error)
        print("PASS · 从未选择情绪参考时关闭试听台，编辑器与分段提示缺少参考，多情绪保留失败，改稿和载入后消除过期提示，无拦截时仍显示任务反馈")

        app.script = String(repeating:"甲",count:120)
        precondition(app.inputProblem(variants:true) == nil && !versions().disabled && !sections().disabled)
        var request = app.snapshot(input.deletingLastPathComponent().appendingPathComponent("unused.wav"))
        request.reference = nil
        request.emotionStamp = nil
        request.emotionSpan = nil
        request.series = SeriesRequest(moods:[.natural,.warm])
        try request.validate()
        app.script += "乙"
        request.script = app.script
        do { try request.validate(); fatalError("121 字被错误接受") } catch is Failure {}
        precondition(versions().disabled && versions().message.contains("120") && versions().error)
        precondition(app.generationIssue == nil && !app.editorFeedback.disabled && !sections().disabled)
        app.script = "第一行\r\n\n  ２"
        precondition(versions().disabled && versions().message.contains("分段") && !sections().disabled)
        app.script = "成功\n\n。！"
        precondition(!versions().disabled)
        app.chosen = [.warm]
        precondition(versions().disabled && versions().message.contains("两种") && !sections().disabled)
        app.chosen = [.natural,.warm]
        print("PASS · 120 字可提交，121 字短句面板及 Job 均拒绝，普通和分段不受限，双朗读行、空行、预设数有明确反馈")

        app.invalidate(.emotion)
        let issue = app.requiredReferenceIssue!
        precondition(versions().message == "准备就绪" && !versions().disabled && !versions().error)
        precondition(sections().disabled && sections().error && sections().message == issue)
        app.startVariants()
        try await wait { app.seriesRun?.takes[0] != nil || !app.busy }
        precondition(app.busy && versions().disabled && !versions().error && versions().message != issue)
        try await wait { !app.busy }
        precondition(app.seriesRun?.takes.count == 2 && !app.failed && app.status.contains("2 / 2"))
        precondition(!versions().error && versions().message == app.status && !versions().disabled)
        precondition(app.editorFeedback.error && app.editorFeedback.disabled && app.editorFeedback.message == issue)
        precondition(sections().message == issue && sections().disabled && !versions().error)
        print("PASS · 情绪参考失效时多版本预检、进度和两项成功均正常，切换分段及普通编辑器仍标红拦截")
        app.script = "单段失败"
        app.startVariants()
        try await wait { !app.busy }
        precondition(app.failed && app.status == "失败 · 多情绪试听限一个分段")
        precondition(versions().error && versions().message == app.status && !versions().disabled)
        precondition(sections().message == issue && app.requiredReferenceIssue == issue)
        app.script = String(repeating:"乙",count:121)
        precondition(versions().disabled && versions().message.contains("120"))
        app.script = "取消"
        precondition(!versions().disabled && !versions().error)
        app.startVariants()
        try await wait { app.seriesRun?.takes[0] != nil || !app.busy }
        app.cancel()
        try await wait { !app.busy }
        precondition(!app.failed && app.status == "已取消" && versions().message == app.status && !versions().error)
        precondition(app.requiredReferenceIssue == issue && sections().disabled && app.seriesRun?.takes[0]?.valid == true)
        app.start()
        precondition(!app.busy && app.failed && app.status == issue)
        app.start(series:SeriesRequest(moods:[]))
        precondition(!app.busy && app.failed && app.status == issue)
        app.mode = 0
        precondition(!app.failed && !sections().disabled && !versions().disabled)
        app.mode = 1
        precondition(app.failed && app.status == issue && sections().disabled && !versions().disabled)
        app.invalidate(.voice)
        precondition(versions().error && versions().disabled && sections().disabled)
        app.load(input,into:.voice,selection:span)
        try await wait { app.loading.isEmpty }
        precondition(app.failed && app.status == issue && !versions().error && !versions().disabled)
        app.load(input,into:.emotion,selection:span)
        try await wait { app.loading.isEmpty }
        precondition(!app.failed && !sections().disabled && app.requiredReferenceIssue == nil)
        print("PASS · 真实失败文案、旧错误后纠正和取消保留首项，随音色与独立情绪切回，音色失效仍阻止两类提交")
    }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "--job" { try child(args[2]); return }
        let real = args.count > 2
        let base = URL(fileURLWithPath:args[1]).appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:base,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:base) }
        let domain = UUID().uuidString
        let defaults = UserDefaults(suiteName:domain)!
        defer { defaults.removePersistentDomain(forName:domain) }
        let exe = real ? URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app/Contents/MacOS/IndexTTSMac") : Bundle.main.executableURL!
        let app = Studio(executable:exe,defaults:defaults,vault:Vault(root:base.appendingPathComponent("store")))
        let input = base.appendingPathComponent("v.wav")
        if real { try fm.copyItem(at:URL(fileURLWithPath:args[2]),to:input) }
        else { try make(input,7) }
        let span = Span(start:0,end:real ? 5 : 2)
        app.load(input,into:.voice,selection:span)
        if real { app.load(input,into:.emotion,selection:span) }
        try await wait { app.loading.isEmpty }
        app.seedText = "478"
        app.mode = 1
        app.strength = 0.6
        app.gap = 180
        if !real { try await variantFeedback(app,input:input,span:span) }
        app.autoHistory = true
        app.script = real ? "早上好。\n欢迎收听。" : "甲\n乙"
        app.start(series:SeriesRequest(moods:[]))
        try await wait { app.seriesRun?.takes[0] != nil || !app.busy }
        guard app.busy || !real, let first = app.seriesRun?.takes[0] else { throw Failure(app.status) }
        if real {
            app.hear(first,muted:true)
            try await wait { app.player?.isPlaying == true }
            precondition(app.busy && app.player?.volume == 0)
            await app.copyTake(first,to:base.appendingPathComponent("early.wav"))
            precondition(app.busy)
            print("PASS · 实际第二段生成期间，首段零音量播放和导出")
        }
        try await wait { !app.busy && app.loading.isEmpty }
        guard !app.failed, let run = app.seriesRun, run.complete, let master = app.output else { throw Failure(app.status) }
        let old = run.takes[1]!
        let firstData = try Data(contentsOf:first.url).dropFirst(44)
        let secondData = try Data(contentsOf:old.url).dropFirst(44)
        let silence = Data(count:(180*22050/1000)*2)
        func verify(_ output:URL, _ last: Data) throws {
            let data = try Data(contentsOf:output)
            precondition(Data(data.dropFirst(44)) == Data(firstData)+silence+last)
        }
        try verify(master,Data(secondData))
        if real {
            let exported = try Data(contentsOf:base.appendingPathComponent("early.wav"))
            precondition(exported.dropFirst(44) == firstData)
        }
        print("PASS · 两段原始 PCM 逐字节一致，单一间隔 3969 帧",firstData.count/2,secondData.count/2)
        app.script = "另一份稿件"
        app.gap = 800
        app.seedText = "100"
        app.mode = 0
        app.settings.temperature = 1.3
        app.redo(1)
        try await wait { !app.busy && app.loading.isEmpty }
        guard var result = app.output, !app.failed, result != master else { throw Failure(app.status) }
        let fresh = run.takes[1]!
        let replacement = try Data(contentsOf:fresh.url).dropFirst(44)
        precondition(fresh.seed != old.seed && replacement != secondData && first.valid && run.takes[0]?.url == first.url)
        precondition(app.history.first?.job?.script == run.source.script && app.history.first?.job?.gap == 180)
        precondition(app.history.first?.job?.reference == input && app.history.first?.job?.options.temperature == 0.8)
        try verify(result,Data(replacement))
        if real { precondition(app.diagnostics.filter{$0.hasPrefix("词元 ")}.count == 1) }
        print("PASS · 编辑后按原稿、双参考与原参数重做，仅合成目标段，新段帧数",replacement.count/2)
        if real {
            try fm.removeItem(at:input)
            app.redo(0)
            precondition(!app.busy && app.output == result && app.seriesNotice.contains("变更"))
            print("PASS · 过期参考阻止重做，保留旧成品")
            try fm.copyItem(at:URL(fileURLWithPath:args[2]),to:input)
            app.load(input,into:.voice,selection:span)
            try await wait { app.loading.isEmpty }
            app.settings = Parameters()
            app.script = "早上好。"
            app.seedText = "478"
            app.chosen = [.warm,.bright]
            app.randomVersions = true
            app.startVariants()
            try await wait { app.seriesRun?.takes[0] != nil || !app.busy }
            guard app.busy, let batch = app.seriesRun, let take = batch.takes[0] else { throw Failure(app.status) }
            app.hear(take,muted:true)
            try await wait { app.player?.isPlaying == true }
            precondition(app.player?.volume == 0)
            let early = base.appendingPathComponent("variant.wav")
            await app.copyTake(take,to:early)
            await app.adopt(0)
            let copy = try Data(contentsOf:early)
            let adopted = try Data(contentsOf:app.output!)
            precondition(copy == adopted && app.busy && app.output != result)
            let record = app.history.first?.job
            precondition(record?.seed == 478 && record?.emotionRows == Mix.rows(seed:478))
            precondition(record?.levels == Mood.warm.levels && record?.segmentSeeds == [take.seed])
            let preserved = app.output
            try await wait { !app.busy && app.loading.isEmpty }
            guard batch.complete, let other = batch.takes[1] else { throw Failure(app.status) }
            let second = try Data(contentsOf:other.url)
            precondition(second != copy && app.output == preserved && other.valid && take.valid)
            print("PASS · 实际随机原型双版本，生成中零音量试听、导出并选为 A，历史原型和种子一致，批次结束不覆盖 A")
        } else {
            for cancel in [true,false] {
                app.cancelled = false // match Studio.start before directly exercising rejoin
                let folder = base.appendingPathComponent(UUID().uuidString)
                try fm.createDirectory(at:folder,withIntermediateDirectories:false)
                let dest = folder.appendingPathComponent("out.wav")
                if !cancel { try make(dest,1) } // force the atomic commit to fail
                app.rejoin(run,index:1,replacement:old,folder:folder,result:dest,persist:false)
                if cancel { app.cancel() }
                try await wait { !app.busy }
                precondition(run.takes[1]?.url == fresh.url && app.output == result && !fm.fileExists(atPath:folder.path))
                precondition(app.failed == !cancel)
                try verify(result,Data(replacement))
            }
            print("PASS · 拼接期间取消和提交冲突均回滚段落、成品并清理暂存")
            var probe = run.source
            probe.series = SeriesRequest(moods:[.natural,.warm])
            let isolated = try SeriesRun(probe,work:base.appendingPathComponent("probe"),persist:false)
            let tid = isolated.request.id.uuidString
            let truncated = isolated.shelf.url.appendingPathComponent("0.wav")
            try WaveJoin.header(22050).write(to:truncated)
            isolated.receive("@begin \(tid) 0")
            isolated.receive("@ready \(tid) 0 0.wav 478")
            precondition(isolated.takes.isEmpty && isolated.errors[0] != nil)
            let link = isolated.shelf.url.appendingPathComponent("1.wav")
            try fm.createSymbolicLink(at:link,withDestinationURL:first.url)
            isolated.receive("@begin \(tid) 1")
            isolated.receive("@ready \(tid) 1 1.wav 479")
            precondition(isolated.takes.isEmpty && isolated.errors[1] != nil)
            print("PASS · 截断和符号链接均未进入就绪列表")
            // The first redo above has already replaced segment two.
            for target in [1,0] {
                let prior = run.takes[target]!, other = run.takes[1-target]!
                app.redo(target)
                try await wait { !app.busy && app.loading.isEmpty }
                guard !app.failed, let changed = run.takes[target], let current = app.output else { throw Failure(app.status) }
                precondition(changed.seed == prior.seed &+ 6 && changed.url != prior.url)
                precondition(other.valid && run.takes[1-target]?.url == other.url)
                let left = try Data(contentsOf:run.takes[0]!.url).dropFirst(44)
                let right = try Data(contentsOf:run.takes[1]!.url).dropFirst(44)
                let combined = try Data(contentsOf:current).dropFirst(44)
                precondition(Data(combined) == Data(left) + silence + right)
            }
            print("PASS · 连续重做第 2、2、1 段，另一段不变，每次仅含一个 3969 帧间隔")
            result = app.output!
            try fm.removeItem(at:input)
            app.redo(0)
            precondition(!app.busy && app.output == result && app.seriesNotice.contains("变更"))
            print("PASS · 过期参考阻止重做，保留旧成品")
            try make(input,7)
            app.load(input,into:.voice)
            try await wait { app.loading.isEmpty }
            app.chosen = [.natural,.warm,.bright]
            app.randomVersions = true
            for name in ["强杀","中断","跳过"] {
                app.script = name
                app.startVariants()
                try await wait { app.seriesRun?.takes[0] != nil || !app.busy }
                guard let batch = app.seriesRun, let take = batch.takes[0] else { throw Failure(app.status) }
                let v1 = batch.source.variant(1), v2 = batch.source.variant(2)
                precondition(v1.seed == 101 && v2.seed == 102 && v1.emotionRows == Mix.rows(seed:101) && v2.emotionRows == Mix.rows(seed:102))
                precondition(batch.source.variant(0).levels == nil && v1.levels != v2.levels)
                if name == "强杀" {
                    let scratch = app.work!
                    await app.copyTake(take,to:base.appendingPathComponent("take.wav"))
                    app.cancel()
                    try await wait { !app.busy }
                    precondition(!fm.fileExists(atPath:scratch.path) && take.valid && app.output == result)
                } else if name == "跳过" {
                    app.hear(take,muted:true)
                    try await wait { app.player?.isPlaying == true }
                    await app.adopt(0)
                    try await wait { !app.busy }
                    precondition(batch.takes.count == 2 && batch.errors[1] != nil && batch.takes[2] != nil)
                    precondition(app.output != result && app.playing == take.url)
                    app.stop()
                } else {
                    try await wait { !app.busy }
                    precondition(app.failed && batch.takes.count == 1 && take.valid && app.output == result)
                }
                let n = batch.takes.count
                batch.receive("@ready \(batch.request.id) 1 1.wav 101")
                precondition(n == batch.takes.count)
            }
            print("PASS · 变体种子与原型隔离，交错/过期事件，强杀和异常保留首项，跳过失败，选用且不中断试听")
            let collision = base.appendingPathComponent("collision.wav")
            try make(collision,9)
            let before = try Stamp(collision)
            do {
                _ = try WaveJoin.assemble([WavePart(file:first.url,stamp:first.stamp)],gap:0,output:collision)
                fatalError("错误覆盖")
            } catch {}
            precondition(before.matches(collision))
            let tooLong = Array(repeating:WavePart(file:first.url,stamp:first.stamp),count:1801)
            do {
                _ = try WaveJoin.assemble(tooLong,gap:0,output:base.appendingPathComponent("too-long.wav"))
                fatalError("超长未拒绝")
            } catch {}
            print("PASS · 原子写入冲突与一小时上限")
        }
        let owned = app.seriesRun!.shelf.url
        let out = app.output!
        var closed = false
        app.close { closed = true }
        precondition(closed && !fm.fileExists(atPath:out.path))
        if !real { try await wait { !fm.fileExists(atPath:owned.path) } }
        print("PASS · 关闭清理，临时导出仅在隔离目录")
    }
}
