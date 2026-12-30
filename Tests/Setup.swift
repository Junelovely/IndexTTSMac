import AppKit
import SwiftUI

@main enum SetupTest {
    @MainActor static func wait(_ setup: ModelSetup) async throws {
        let start = Date()
        while setup.active && Date().timeIntervalSince(start)<65 { try await Task.sleep(nanoseconds:100_000_000) }
        precondition(!setup.active)
    }
    @MainActor static func main() async throws {
        let app = URL(fileURLWithPath:CommandLine.arguments[1])
        let assets = app.appendingPathComponent("Contents/Resources")
        let exe = app.appendingPathComponent("Contents/MacOS/IndexTTSMac")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:scratch) }
        let name=UUID().uuidString
        let defaults=UserDefaults(suiteName:name)!
        defer { defaults.removePersistentDomain(forName:name) }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let source = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
        let valid = scratch.appendingPathComponent("isolated",isDirectory:true)
        let fm = FileManager.default
        try fm.createDirectory(at:valid,withIntermediateDirectories:false)
        for asset in try ModelAsset.read(assets) {
            let file = source.appendingPathComponent(asset.name)
            let copy = valid.appendingPathComponent(asset.name)
            guard clonefile(file.path,copy.path,UInt32(CLONE_NOFOLLOW)) == 0,
                  (try Stamp(copy)).identity?.inode != (try Stamp(file)).identity?.inode else {
                throw Failure("本测试需同卷 APFS 隔离副本")
            }
        }
        func light(_ dir:URL, _ bundle:URL) -> Bool {
            do { try ModelAudit.preflight(dir,resources:bundle); return true }
            catch { return false }
        }
        precondition(light(valid,assets))
        let fake = scratch.appendingPathComponent("resources")
        try fm.createDirectory(at:fake,withIntermediateDirectories:false)
        for group in ["main","converted"] {
            try fm.copyItem(at:assets.appendingPathComponent(group+".sha256"),to:fake.appendingPathComponent(group+".sha256"))
        }
        let manifest = fake.appendingPathComponent("main.sha256")
        var bad = try Data(contentsOf:manifest)
        bad[0] ^= 1
        try bad.write(to:manifest)
        precondition(!light(valid,fake))
        for name in ["config.json","tokenizer.model"] {
            let file = valid.appendingPathComponent(name)
            let held = scratch.appendingPathComponent(name)
            try fm.moveItem(at:file,to:held)
            precondition(!light(valid,assets))
            try fm.createSymbolicLink(at:file,withDestinationURL:held)
            precondition(!light(valid,assets))
            try fm.removeItem(at:file)
            var content = try Data(contentsOf:held)
            try content.dropLast().write(to:file)
            precondition(!light(valid,assets))
            if name == "config.json" {
                content[1] ^= 1
                try content.write(to:file)
                precondition(!light(valid,assets))
            }
            try fm.removeItem(at:file)
            try fm.moveItem(at:held,to:file)
        }
        print("PASS · pinned manifest, missing, symlink, truncation and changed config rejected on isolated copies")
        let empty = scratch.appendingPathComponent("empty",isDirectory:true)
        try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:true)
        let studio=Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        studio.model=empty
        let setup=ModelSetup(defaults:defaults,resources:assets)
        setup.startup(studio)
        try await wait(setup)
        precondition(setup.shown && !setup.active && !studio.busy)
        print("PASS · first launch shows prompt, no implicit download")
        setup.message=nil
        if CommandLine.arguments.count > 3 {
            let destination=URL(fileURLWithPath:CommandLine.arguments[3])
            for variant in ["start","progress","paused"] {
                setup.active=(variant=="progress")
                setup.paused=(variant=="paused")
                if variant != "start" {
                    setup.progress=ModelProgress(label:"3 / 11 · gpt.safetensors",received:2_046_900_000,total:6_090_372_188,rate:23_900_000)
                }
                let host=NSHostingView(rootView:ModelSetupView(setup:setup,studio:studio))
                let size=host.fittingSize
                let win=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:.borderless,backing:.buffered,defer:false)
                win.isReleasedWhenClosed=false
                win.contentView=host
                win.appearance=NSAppearance(named:.aqua)
                win.setFrameOrigin(NSPoint(x:-4000,y:-3000))
                win.orderBack(nil)
                try await Task.sleep(nanoseconds:250_000_000)
                host.layoutSubtreeIfNeeded()
                let buffer=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
                host.cacheDisplay(in:host.bounds,to:buffer)
                try buffer.representation(using:.png,properties:[:])!.write(to:destination.appendingPathComponent(variant+".png"))
                win.orderOut(nil)
                win.close()
            }
        }
        setup.active=false
        setup.setFolder(empty)
        setup.download(studio)
        setup.pause()
        try await wait(setup)
        let resume=ModelSetup(defaults:defaults,resources:assets)
        resume.startup(studio)
        precondition(resume.shown && resume.paused && resume.folder.standardizedFileURL == empty.standardizedFileURL)
        print("PASS · pending directory restored")
        resume.verify(empty,studio:studio)
        try await wait(resume)
        precondition(resume.shown && resume.message != nil && !studio.checked)
        print("PASS · invalid import rejected")
        resume.verify(valid,studio:studio)
        try await wait(resume)
        guard !resume.shown && studio.checked && !studio.failed && !resume.paused else { throw Failure(studio.status) }
        print("PASS · valid import checked with app binary")
        let next=Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        let fresh=ModelSetup(defaults:defaults,resources:assets)
        fresh.startup(next)
        try await wait(fresh)
        precondition(!fresh.shown && next.model == valid && next.modelState == .ready && !next.checked && next.canSubmit)
        precondition(!next.diagnostics.contains("校验 config.json"))
        print("PASS · relaunch preflight available without starting a worker or claiming verified")
        fresh.verify(empty,studio:next)
        try await wait(fresh)
        precondition(fresh.shown && fresh.message?.contains("config.json") == true && next.model == valid)
        precondition(next.modelState == .ready && !next.checked && defaults.url(forKey:"model") == valid)
        precondition(!next.diagnostics.contains("校验 gpt.safetensors"))
        fresh.dismiss()
        print("PASS · bad import kept old ready path and error without rescanning it")

        let race = Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        let stale = ModelSetup(defaults:defaults,resources:assets)
        stale.startup(race)
        stale.verify(empty,studio:race)
        try await wait(stale)
        precondition(stale.shown && stale.message?.contains("config.json") == true)
        precondition(race.model == valid && race.modelState == .ready && !race.checked)
        let later = Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        let delayed = ModelSetup(defaults:defaults,resources:assets)
        delayed.startup(later)
        later.select(empty)
        try await wait(delayed)
        while later.busy { try await Task.sleep(for:.milliseconds(10)) }
        precondition(later.model == empty && later.modelState == .invalid && !later.checked)
        print("PASS · superseded startup cannot undo later validation failure, failed import rechecks interrupted old preflight")

        if let ref = ProcessInfo.processInfo.environment["INDEXTTS_TEST_VERIFY_REF"] {
            next.load(URL(fileURLWithPath:ref),into:.voice,selection:Span(start:0,end:5))
            while !next.loading.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            next.script = "早上好。"
            next.seedText = "478"
            next.autoHistory = false
            precondition(!next.editorFeedback.disabled && !next.seriesFeedback(variants:true).disabled && !next.seriesFeedback(variants:false).disabled)
            next.start()
            while next.busy && next.modelState != .checking { try await Task.sleep(for:.milliseconds(5)) }
            precondition(next.busy)
            next.cancel()
            while next.busy { try await Task.sleep(for:.milliseconds(10)) }
            precondition(next.modelState == .ready && next.generationIssue == nil && !next.checked)
            next.profiling = true
            next.start()
            while next.busy || !next.loading.isEmpty { try await Task.sleep(for:.milliseconds(20)) }
            guard next.checked, !next.failed, next.output != nil else { throw Failure(next.status) }
            let detail = next.diagnostics.filter { $0.hasPrefix("诊断 ") }
            precondition(detail.count == 6 && detail.allSatisfy { $0.utf8.count < 512 })
            print("PASS · three submission paths enabled, cancel during verify returned to ready, successful retry promoted to valid, six diagnostic lines retained")
        }
        let tok = valid.appendingPathComponent("tokenizer.model")
        let original = try Data(contentsOf:tok)
        var broken = original
        broken[100] ^= 1
        try broken.write(to:tok,options:.atomic)
        precondition(light(valid,assets))
        let corrupt = Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        let screen = ModelSetup(defaults:defaults,resources:assets)
        screen.startup(corrupt)
        try await wait(screen)
        precondition(corrupt.modelState == .ready && !corrupt.checked)
        if let ref = ProcessInfo.processInfo.environment["INDEXTTS_TEST_VERIFY_REF"] {
            corrupt.load(URL(fileURLWithPath:ref),into:.voice,selection:Span(start:0,end:5))
            while !corrupt.loading.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
            corrupt.script = "早上好。"
            corrupt.start()
            while corrupt.busy { try await Task.sleep(for:.milliseconds(20)) }
        } else {
            screen.verify(valid,studio:corrupt)
            try await wait(screen)
        }
        precondition(corrupt.modelState == .invalid && corrupt.failed && !corrupt.canSubmit && corrupt.output == nil)
        precondition(corrupt.status.contains("tokenizer.model") && !corrupt.diagnostics.contains(where: { $0.hasPrefix("加载 ") }))
        screen.verify(valid,studio:corrupt)
        corrupt.cancel()
        try await wait(screen)
        precondition(corrupt.modelState == .invalid)
        try original.write(to:tok,options:.atomic)
        screen.verify(valid,studio:corrupt)
        try await wait(screen)
        precondition(corrupt.checked && !screen.shown && corrupt.diagnostics.filter { $0.hasPrefix("校验 ") }.count == 11)
        print("PASS · same-size one-byte change caught before loading, invalid survived cancellation, manual full check recovered")
        next.close {}
        let download=ModelSetup(defaults:defaults,resources:assets)
        download.shown=true
        download.setFolder(valid)
        download.download(corrupt)
        try await wait(download)
        guard !download.shown && corrupt.checked else { throw Failure(next.status) }
        print("PASS · install completion returns to the workbench")
    }
}
