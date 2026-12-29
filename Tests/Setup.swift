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
        let valid = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
        let empty = scratch.appendingPathComponent("empty",isDirectory:true)
        try FileManager.default.createDirectory(at:empty,withIntermediateDirectories:true)
        let studio=Studio(executable:exe,defaults:defaults,vault:Vault(root:scratch))
        studio.model=empty
        let setup=ModelSetup(defaults:defaults,resources:assets)
        setup.startup(studio)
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
        guard !fresh.shown && next.checked else { throw Failure(next.status) }
        print("PASS · verified path remembered, setup skipped on relaunch")
        let download=ModelSetup(defaults:defaults,resources:assets)
        download.shown=true
        download.setFolder(valid)
        download.download(next)
        try await wait(download)
        guard !download.shown && next.checked else { throw Failure(next.status) }
        print("PASS · install completion returns to the workbench")
    }
}
