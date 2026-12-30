import AppKit

// Compile this same probe with each worktree's Swift sources. Each invocation
// starts with a fresh preference domain, pointing only at the supplied model.
@main enum StartupTiming {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let app = URL(fileURLWithPath:args[1],isDirectory:true)
        let model = URL(fileURLWithPath:args[2],isDirectory:true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let domain = UUID().uuidString
        let prefs = UserDefaults(suiteName:domain)!
        defer {
            prefs.removePersistentDomain(forName:domain)
            try? FileManager.default.removeItem(at:root)
        }
        prefs.set(model,forKey:"model")
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        let studio = Studio(executable:app.appendingPathComponent("Contents/MacOS/IndexTTSMac"),
                            defaults:prefs,vault:Vault(root:root))
        let setup = ModelSetup(defaults:prefs,resources:app.appendingPathComponent("Contents/Resources"))
        let start = ProcessInfo.processInfo.systemUptime
        setup.startup(studio)
        while setup.active || studio.busy {
            try await Task.sleep(for:.milliseconds(1))
            precondition(ProcessInfo.processInfo.systemUptime-start < 40)
        }
        let elapsed = ProcessInfo.processInfo.systemUptime-start
        studio.script = "测试"
        precondition(!setup.shown && studio.generationIssue == "请先选择参考音色")
        print("setup_to_ready_ms",Int(elapsed*1000),"checked",studio.checked,"full_scans",studio.diagnostics.filter{$0=="校验 config.json"}.count)
        fflush(stdout)
        if let ref = ProcessInfo.processInfo.environment["INDEXTTS_TEST_VERIFY_REF"] {
            studio.load(URL(fileURLWithPath:ref),into:.voice,selection:Span(start:0,end:5))
            while !studio.loading.isEmpty { try await Task.sleep(for:.milliseconds(5)) }
            precondition(studio.generationIssue == nil)
            let previous = studio.modelState
            studio.start()
            while studio.busy && !studio.diagnostics.contains("校验 gpt.safetensors") {
                try await Task.sleep(for:.milliseconds(1))
            }
            precondition(studio.busy && studio.modelState == .checking)
            let scratch = studio.work!
            let begin = ProcessInfo.processInfo.systemUptime
            studio.cancel()
            while studio.busy { try await Task.sleep(for:.milliseconds(1)) }
            precondition(studio.modelState == previous && studio.generationIssue == nil && studio.status == "已取消")
            precondition(!FileManager.default.fileExists(atPath:scratch.path))
            print("cancel_to_cleanup_ms", Int((ProcessInfo.processInfo.systemUptime-begin)*1000))
        }
        studio.close {}
    }
}
