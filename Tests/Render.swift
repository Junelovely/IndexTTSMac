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
        studio.start(checkOnly:true)
        let end = Date().addingTimeInterval(16)
        while studio.busy && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.05)) }
        precondition(studio.checked)
        studio.status = "示例 · 仅展示界面"
        for (w,h) in [(860,590),(1100,760),(1440,900)] {
            for dark in [false,true] {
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
    }
}
