import AppKit
import SwiftUI

@main enum Render {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath:CommandLine.arguments[1])
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let sample = URL(fileURLWithPath:ProcessInfo.processInfo.environment["INDEXTTS_TEST_EXAMPLES"]!).appendingPathComponent("voice_01.wav")
        let studio = Studio(executable:URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app/Contents/MacOS/IndexTTSMac"),defaults:defaults,vault:Vault(root:root))
        studio.voice = sample
        studio.clips[.voice] = try AudioFiles.inspect(sample,reference:true)
        studio.clips[.result] = try AudioFiles.inspect(sample,reference:false)
        studio.clips[.voice]?.selection = Span(start:0.12,end:2.08)
        studio.clips[.result]?.selection = Span(start:0.31,end:2.2)
        studio.script = "清晨的第一班渡轮，轻轻靠上码头。\n\n今天是 2026 年的最后一个周末。趁风还小，一起去海边走走吧。"
        studio.mode = 2
        studio.levels = [0.33,0,0,0,0,0.08,0,0.35]
        let light = ProcessInfo.processInfo.environment["INDEXTTS_RENDER_PREFLIGHT"] == "1"
        let startup = ModelSetup(defaults:defaults,resources:URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app/Contents/Resources"))
        if light { startup.startup(studio) } else { studio.start(checkOnly:true) }
        let end = Date().addingTimeInterval(16)
        while (studio.busy || startup.active) && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
        precondition(light ? studio.canSubmit && !studio.checked : studio.checked)
        studio.status = "示例 · 仅展示界面"
        let p1 = ProcessInfo.processInfo.environment["INDEXTTS_RENDER_P1"] == "1"
        var dialogueDemo: SeriesRun?
        if p1 {
            try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
            func fixture(_ request:SeriesRequest) throws -> SeriesRun {
                var job = studio.snapshot(root.appendingPathComponent("out.wav"))
                job.series = request
                if let first = request.dialogue?.first { job.script = first }
                job.seed = 478
                let run = try SeriesRun(job,work:root.appendingPathComponent("work"),persist:false)
                run.parts = [Segment(text:"清晨的第一班渡轮，轻轻靠上码头。",pieces:["稿"]),
                             Segment(text:"趁风还小，一起去海边走走吧。",pieces:["稿"],line:2)]
                var wav = WaveJoin.header(22050)
                wav.append(Data(repeating:3,count:44100))
                try wav.write(to:run.shelf.url.appendingPathComponent("0.wav"))
                run.takes[0] = try Take(run.shelf,index:0,seed:478)
                run.current = 1
                return run
            }
            studio.inlineRun = try fixture(SeriesRequest(moods:[],inline:true))
            studio.busy = true
            studio.progress = 0.65
            studio.status = "第 2 / 2 段 · 扩散 5 / 25"
            studio.dialogueText = "早上好。\n请进。\n今天晴。\n出发吧。"
            dialogueDemo = try fixture(SeriesRequest(moods:[],dialogue:studio.dialogueLines))
        }
        for (w,h) in [(860,590),(1100,760),(1440,900)] {
            for dark in [false,true] {
                if p1, let run = studio.inlineRun {
                    studio.stop()
                    studio.following = dark ? 1 : nil
                    if !dark && w == 860 { studio.playbackIssue = "播放失败，请检查音频和输出设备" }
                    if dark && w == 1440 {
                        let second = run.shelf.url.appendingPathComponent("1.wav")
                        try FileManager.default.copyItem(at:run.takes[0]!.url,to:second)
                        run.takes[1] = try Take(run.shelf,index:1,seed:479)
                        run.current = nil
                        studio.status = "正在拼接成品…"
                        // Hold the pause for off-screen rendering, never start audio.
                        studio.gapTask = Task { try? await Task.sleep(for:.seconds(10)) }
                        precondition(studio.continuationMessage == "段间停顿 · 220 ms")
                    }
                }
                let size = NSSize(width:w,height:h)
                let window = NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless],backing:.buffered,defer:false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
                let view = NSHostingView(rootView:WindowContent(studio:studio).environment(\.colorScheme,dark ? .dark : .light).frame(width:CGFloat(w),height:CGFloat(h)))
                view.frame = NSRect(origin:.zero,size:size)
                window.contentView = view
                window.setContentSize(size)
                window.setFrameOrigin(NSPoint(x:-4000,y:-3000))
                window.orderBack(nil)
                RunLoop.main.run(until:Date().addingTimeInterval(0.8))
                view.layoutSubtreeIfNeeded()
                window.display()
                let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                view.cacheDisplay(in:view.bounds,to:bitmap)
                let name = "\(w)x\(h)-\(dark ? "dark" : "light").png"
                try bitmap.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
                print(name,view.bounds.size)
                window.orderOut(nil)
                window.close()
            }
        }
        if let path = ProcessInfo.processInfo.environment["INDEXTTS_ISOLATED_HOME"] {
            let home = FileManager.default.homeDirectoryForCurrentUser
            guard home.resolvingSymlinksInPath().path==URL(fileURLWithPath:path).resolvingSymlinksInPath().path,
                  FileManager.default.fileExists(atPath:home.appendingPathComponent(".mcp-test").path) else { exit(90) }
            studio.busy = false
            studio.stop()
            try capturePanel("mcp-disabled.png",dark:false,drawer:.mcp)
            try MCPPolicy.grantTemporary([studio.clips[.voice]!])
            try MCPPolicy.update { $0.enabled = true }
            try capturePanel("mcp-enabled.png",dark:true,drawer:.mcp)
        }
        if p1 {
            studio.stop()
            studio.inlineRun = nil
            studio.seriesRun = dialogueDemo
            studio.status = "台词 2 / 4 · 生成语音编码"
            try capturePanel("dialogue-light.png",dark:false)
            studio.playbackIssue = "播放失败，请检查音频和输出设备"
            try capturePanel("dialogue-dark.png",dark:true)
            studio.busy = false
            studio.close {}
            return
        }
        if light { studio.close {}; return }
        // Exercise the same sheet and file publication path using the test vault.
        let export = root.appendingPathComponent("export.wav")
        var saved: Entry?
        Task { saved = try? await studio.vault.saveResult(studio.snapshot(sample),privateSources:[]) }
        let deadline = Date().addingTimeInterval(5)
        while saved == nil && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.04)) }
        guard let saved else { throw Failure("测试历史未保存") }
        let historyWindow = NSWindow(contentRect:NSRect(x:0,y:0,width:630,height:500),styleMask:[.borderless],backing:.buffered,defer:false)
        historyWindow.isReleasedWhenClosed = false
        historyWindow.appearance = NSAppearance(named:.aqua)
        let sheet = NSHostingView(rootView:DrawerView(studio:studio,drawer:.history).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.light))
        historyWindow.contentView = sheet
        historyWindow.setContentSize(NSSize(width:630,height:500))
        historyWindow.setFrameOrigin(NSPoint(x:-4000,y:-3000))
        historyWindow.orderBack(nil)
        RunLoop.main.run(until:Date().addingTimeInterval(0.5))
        for duplicate in [false,true] {
            let name = duplicate ? "history-conflict.png" : "history-success.png"
            var complete = false
            Task {
                await studio.exportHistory(studio.vault.audio(saved),to:export)
                complete = true
            }
            let until = Date().addingTimeInterval(5)
            while !complete && Date() < until { RunLoop.main.run(until:Date().addingTimeInterval(0.04)) }
            precondition(complete && studio.libraryNotice?.error == duplicate)
            RunLoop.main.run(until:Date().addingTimeInterval(0.25))
            sheet.layoutSubtreeIfNeeded()
            historyWindow.display()
            let image = sheet.bitmapImageRepForCachingDisplay(in:sheet.bounds)!
            sheet.cacheDisplay(in:sheet.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
            print(name,sheet.bounds.size)
        }
        historyWindow.orderOut(nil)
        historyWindow.close()
        for segments in [false,true] {
            let work = root.appendingPathComponent("view-work")
            var job = studio.snapshot(work.appendingPathComponent("result.wav"))
            if !segments { job.script = "清晨的第一班渡轮，轻轻靠上码头。" }
            job.series = SeriesRequest(moods:segments ? [] : Mood.allCases)
            let run = try SeriesRun(job,work:work,persist:false)
            if segments {
                run.parts = try Plan.rows(job.script,limit:job.options.maxTextTokensPerSegment,tokenizer:Plan.verifiedTokenizer(studio.model))
            }
            for i in 0..<(segments ? run.count : 2) {
                var wav = WaveJoin.header(22050)
                wav.append(Data(repeating:1,count:44100))
                try wav.write(to:run.shelf.url.appendingPathComponent("\(i).wav"))
                run.takes[i] = try Take(run.shelf,index:i,seed:UInt64(478+i))
            }
            run.ended = segments
            if !segments { run.current = 2 }
            studio.seriesRun = run
            studio.failed = false
            studio.busy = !segments
            studio.progress = segments ? nil : 0.55
            studio.status = segments ? "示例 · 全稿已生成" : "示例 · 第 3 个版本"
            studio.chosen = Set(Mood.allCases)
            try capturePanel(segments ? "segments-dark.png" : "versions-light.png",dark:segments)
        }
        // Opt in with an authorized, synthetic reference. Run the signed app
        // through Studio, then capture the real job outcomes in the panel.
        if let path = ProcessInfo.processInfo.environment["INDEXTTS_TEST_SERIES_REF"] {
            func waitForIdle() throws {
                let stop = Date().addingTimeInterval(75)
                while (studio.busy || !studio.loading.isEmpty) && Date() < stop {
                    RunLoop.main.run(until:Date().addingTimeInterval(0.05))
                }
                guard !studio.busy && studio.loading.isEmpty else { throw Failure("试听任务超时") }
            }
            studio.script = "早上好。"
            studio.mode = 1
            studio.load(URL(fileURLWithPath:path),into:.voice,selection:Span(start:0,end:5))
            try waitForIdle()
            studio.invalidate(.emotion)
            studio.chosen = [.natural,.warm]
            studio.seedText = "478"
            studio.autoHistory = false
            let problem = studio.requiredReferenceIssue!
            precondition(studio.seriesFeedback(variants:false).message == problem)
            try capturePanel("sections-reference-invalid.png",dark:true)
            studio.seriesRun = nil
            precondition(!studio.seriesFeedback(variants:true).error)
            try capturePanel("versions-ready.png",dark:false)
            studio.settings.maxTextTokensPerSegment = 32
            studio.script = String(repeating:"早上好。",count:10)
            precondition(!studio.seriesFeedback(variants:true).disabled)
            studio.startVariants()
            try waitForIdle()
            let error = studio.seriesFeedback(variants:true)
            precondition(error.error && error.message.contains("限一个分段") && studio.requiredReferenceIssue == problem)
            try capturePanel("versions-token-error.png",dark:false)
            print("PASS · 实际引擎拒绝单行多段，保留独立情绪错误且仅显示任务失败原因")
            studio.script = String(repeating:"晴",count:121)
            let blocked = studio.seriesFeedback(variants:true)
            precondition(blocked.disabled && blocked.message.contains("120"))
            try capturePanel("versions-limit.png",dark:false)
            studio.script = "早上好。"
            studio.settings = Parameters()
            studio.startVariants()
            try waitForIdle()
            let success = studio.seriesFeedback(variants:true)
            guard !studio.failed, !success.error, studio.seriesRun?.takes.count == 2, success.message.contains("2 / 2"),
                  studio.editorFeedback.error, studio.editorFeedback.message == problem else { throw Failure(studio.status) }
            try capturePanel("versions-complete.png",dark:false)
            print("PASS · 实际同音色两版本生成成功，短句面板无红色误报，普通编辑器仍保留失效提示")
            studio.close {}
        }

        func capturePanel(_ name: String,dark: Bool,drawer:Drawer = .series) throws {
            let window = NSWindow(contentRect:NSRect(x:0,y:0,width:630,height:500),styleMask:[.borderless],backing:.buffered,defer:false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            let view = NSHostingView(rootView:DrawerView(studio:studio,drawer:drawer).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,dark ? .dark : .light))
            window.contentView = view
            window.setContentSize(NSSize(width:630,height:500))
            window.setFrameOrigin(NSPoint(x:-4000,y:-3000))
            window.orderBack(nil)
            RunLoop.main.run(until:Date().addingTimeInterval(0.6))
            view.layoutSubtreeIfNeeded()
            window.display()
            let image = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:image)
            try image.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
            print(name,view.bounds.size)
            window.orderOut(nil)
            window.close()
        }
    }
}
