import Foundation

extension Lifecycle {
    @MainActor static func reopen(_ folder: URL,suite: String) async throws {
        let defaults = UserDefaults(suiteName:suite)!
        let app = Studio(defaults:defaults,vault:Vault(root:folder))
        await app.refresh()
        guard app.autoHistory, let record = app.history.first, let sound = app.voices.first else {
            throw Failure("未能跨进程重新打开历史或音色库")
        }
        app.restore(record)
        app.load(app.vault.audio(record),into:.comparison)
        try await wait { app.loading.isEmpty }
        precondition(app.seedText == "55" && app.mode == 2 && app.clips[.voice] != nil &&
                     app.clips[.comparison] != nil && app.randomEmotion && app.settings.topK == 37)
        app.listen(.comparison,selected:true,muted:true)
        try await wait { app.player?.isPlaying == true }
        app.load(app.vault.audio(sound),into:.voice)
        try await wait { app.loading.isEmpty }
        app.listen(.voice,selected:true,muted:true)
        try await wait { app.player?.isPlaying == true }
        precondition(app.playingLane == .voice && app.player?.volume == 0)
        app.stop()
        app.close {}
    }
    @MainActor static func storage(_ root: URL, defaults: UserDefaults, suite: String) async throws {
        let fm = FileManager.default
        let folder = root.appendingPathComponent("Store")
        let store = Vault(root:folder,count:2)
        let src = root.appendingPathComponent("external.wav")
        let out = root.appendingPathComponent("original-output.wav")
        try fm.copyItem(at:example,to:src)
        try fm.copyItem(at:example,to:out)
        let voice = try AudioFiles.inspect(src,reference:true,selection:Span(start:0.2,end:1.6))
        let item = try await store.saveVoice(voice,name:"测试音色",category:"示例")
        let url = store.audio(item)
        let independent = try AudioFiles.inspect(url,reference:true)
        precondition(abs(independent.duration-1.4) < 0.0001)
        let app = Studio(defaults:defaults,vault:store)
        precondition(!app.autoHistory)
        let examples = try Sample.read(example.deletingLastPathComponent())
        precondition(examples.count == 10 && examples[8].levels[2] == 0.8 && examples[9].levels[6] == 1)
        app.use(examples.first(where:{$0.mode == 1})!)
        try await wait { app.loading.isEmpty }
        precondition(app.reference != nil && app.voice != nil && app.snapshot(out).emotionSpan != nil)
        app.use(Sample.local[0])
        precondition(app.mode == 2 && app.voice != nil && app.reference == nil)
        let bad = root.appendingPathComponent("cases.jsonl")
        try String(repeating:"{\"prompt_audio\":\"../external.wav\",\"emo_mode\":0,\"text\":\"示例\"}\n",count:10).write(to:bad,atomically:true,encoding:.utf8)
        do { _ = try Sample.read(root); fatalError("未拒绝异常示例") } catch {}
        print("PASS · 常规示例 10 组、独立情绪、手动权重、本地预设与非法示例路径")
        app.load(src,into:.voice,selection:voice.selection)
        app.load(out,into:.result)
        try await wait { app.loading.isEmpty }
        app.pin()
        try await wait { !app.busy && app.loading.isEmpty }
        let pinned = app.pinned!
        precondition(pinned != out && app.clips[.comparison]?.url == pinned)
        app.randomEmotion = true
        app.strength = 0.6
        app.seedText = "55"
        app.gap = 140
        app.settings.topK = 37
        let job = app.snapshot(out)
        app.autoHistory = true
        _ = try await store.saveResult(job,privateSources:[])
        app.close {}
        precondition(!fm.fileExists(atPath:pinned.path))
        precondition(defaults.synchronize())
        let process = Process()
        process.executableURL = Bundle.main.executableURL!
        process.arguments = ["--reopen",folder.path,suite]
        try process.run()
        try await wait(20) { !process.isRunning }
        precondition(process.terminationStatus == 0)
        print("PASS · 新进程重新载入开关、历史成品、音色库及随机参数，零音量从 B 切换到音色并停止")
        let next = Studio(defaults:defaults,vault:Vault(root:folder))
        await next.refresh()
        precondition(next.autoHistory && next.history.count == 1 && next.voices.count == 1)
        let first = next.history[0]
        precondition(!first.missingVoice)
        next.restore(first)
        try await wait { next.loading.isEmpty }
        precondition(next.clips[.voice]?.selection == voice.selection && next.settings == job.options)
        precondition(next.script == job.script && next.seedText == "55" && next.randomEmotion && next.levels == job.levels)
        precondition(next.gap == 140 && next.strength == 0.6 && next.mode == 2)
        let reloaded = store.audio(first)
        next.load(reloaded,into:.comparison)
        try await wait { next.loading.isEmpty }
        let exported = root.appendingPathComponent("archive-export.wav")
        await next.export(next.clips[.comparison]!,selected:false,to:exported)
        precondition(!next.failed)
        await next.export(next.clips[.comparison]!,selected:false,to:exported)
        precondition(next.failed)
        let permissions = try fm.attributesOfItem(atPath:store.directory(first).path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o700)
        print("PASS · 历史开关、独立实例重读、参数/稿件/选区恢复、0700、A/B 临时副本清理、历史导出拒绝覆盖")
        let kept = try await store.saveResult(job,privateSources:[src])
        try fm.removeItem(at:src)
        precondition(first.missingVoice && !kept.missingVoice && kept.job?.voice != src)
        next.restore(first)
        next.start()
        precondition(next.voice == nil && next.issues[.voice] != nil && !next.busy && next.failed)
        next.restore(kept)
        try await wait { next.loading.isEmpty }
        precondition(next.voice == kept.job?.voice && next.privateSources.contains(next.voice!))
        let third = try await store.saveResult(next.snapshot(out),privateSources:next.privateSources)
        let current = try await store.list(.history)
        precondition(current.count == 2 && current.allSatisfy{$0.id != first.id} && !third.missingVoice)
        let foreign = store.directory(third).appendingPathComponent("ignore-me")
        try Data([1,2,3]).write(to:foreign)
        let trap = store.folder(.history).appendingPathComponent(UUID().uuidString)
        try fm.createSymbolicLink(at:trap,withDestinationURL:root)
        try await store.clearHistory()
        let empty = try await store.list(.history)
        precondition(empty.isEmpty && [trap,foreign,exported,url,out].allSatisfy{fm.fileExists(atPath:$0.path)})
        var normal = job
        normal.voice = url
        normal.voiceStamp = independent.stamp
        normal.voiceSpan = independent.selection
        let size = try Stamp(out).size
        let small = Vault(root:folder,bytes:size + 4096)
        _ = try await small.saveResult(normal,privateSources:[])
        let latest = try await small.saveResult(normal,privateSources:[])
        let pruned = try await small.list(.history)
        precondition(pruned.count == 1 && pruned.first?.id == latest.id && !latest.missingVoice)
        try await store.remove(item)
        precondition(latest.missingVoice && fm.fileExists(atPath:exported.path))
        try await store.clearHistory()
        print("PASS · 模拟录音副本、外部引用失效拦截、数量与字节轮换、音色库独立副本、忽略符号链接和非管理文件")
        next.autoHistory = false
        next.close {}
        let tiny = Studio(defaults:defaults,vault:Vault(root:folder,bytes:1))
        precondition(!tiny.autoHistory)
        tiny.autoHistory = true
        tiny.load(out,into:.voice)
        try await wait { tiny.loading.isEmpty }
        tiny.script = "测试容量"
        tiny.start()
        try await wait { !tiny.busy && tiny.loading.isEmpty }
        precondition(tiny.failed && tiny.status.contains("立即导出") && tiny.output != nil)
        let backup = root.appendingPathComponent("backup.wav")
        await tiny.export(tiny.clips[.result]!,selected:false,to:backup)
        tiny.close {}
        precondition(fm.fileExists(atPath:backup.path))
        print("PASS · 自动保存超限失败可手动救回成品")
    }
}
