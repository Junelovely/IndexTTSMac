import Foundation
import AppKit

@main enum MCPControl {
    @MainActor static func main() async throws {
        let argv = CommandLine.arguments
        let fm = FileManager.default
        let root = fm.homeDirectoryForCurrentUser
        guard let expected = ProcessInfo.processInfo.environment["INDEXTTS_ISOLATED_HOME"],
              root.resolvingSymlinksInPath().path==URL(fileURLWithPath:expected).resolvingSymlinksInPath().path,
              fm.fileExists(atPath:root.appendingPathComponent(".mcp-test").path) else { exit(90) }
        let voice = root.appendingPathComponent("fixture.wav")
        let exe = URL(fileURLWithPath:fm.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app/Contents/MacOS/IndexTTSMac")
        let vault = Vault()
        let directory = root.appendingPathComponent("project")
        switch argv[1] {
        case "--job":
            if argv[2].hasSuffix("job.json") { print("@busy"); exit(75) }
            signal(SIGTERM,SIG_IGN)
            sleep(20)
        case "timeout":
            let worker = Worker(idleLimit:.milliseconds(300))
            let result:Worker.Exit = await withCheckedContinuation { continuation in
                worker.start(executable:Bundle.main.executableURL!,request:root.appendingPathComponent("timeout.json"),
                             onLine:{ _ in },completion:{continuation.resume(returning:$0)})
            }
            precondition(!result.success && result.safeToClean && result.diagnostic.contains("无进度"))
            print("PASS shortened idle watchdog with SIGTERM-ignoring child")
        case "race":
            // The gate was free when Studio probed it, but the worker lost the race.
            let app = Studio(executable:Bundle.main.executableURL!,defaults:.standard,vault:vault)
            app.acceptPreflight()
            app.start(checkOnly:true)
            while app.busy { try await Task.sleep(for:.milliseconds(20)) }
            precondition(app.engineBusy && app.modelState == .ready && !app.checked)
            print("PASS late @busy preserves checkOnly preflight state")
        case "grant":
            let clip = try AudioFiles.inspect(voice,reference:true,selection:Span(start:0,end:5))
            let granted = try await vault.saveVoice(clip,name:"Example",category:"fixture")
            _ = try await vault.saveVoice(clip,name:"NotShared",category:"fixture")
            try MCPPolicy.grant(granted)
            try MCPPolicy.update { $0.enabled = true }
            print(try MCPPolicy.read().voices.first!.id)
        case "temporary":
            let clip = try AudioFiles.inspect(voice,reference:true,selection:Span(start:0.5,end:2.5))
            try MCPPolicy.grantTemporary([clip,clip],lifetime:Double(argv[2])!)
            print(try MCPPolicy.read().voices.last!.id)
        case "revoke":
            try MCPPolicy.update { p in p.voices.removeAll { $0.id.uuidString==argv[2] } }
        case "enable","disable": try MCPPolicy.update { $0.enabled = argv[1]=="enable" }
        case "project":
            try LocalLock.directory(directory)
            try MCPPolicy.update { $0.project = try DirectoryGrant(directory) }
        case "rotate": MCPOutput.rotate(now:Date().addingTimeInterval(604801))
        case "interrupt":
            guard let state = MCPTicket.active().first(where:{$0.id.uuidString==argv[2]}) else { exit(91) }
            try state.interrupt()
        case "dock":
            if let proc = NSRunningApplication(processIdentifier:Int32(argv[2])!) {
                precondition(proc.activationPolicy != .regular)
                print("nonregular")
            } else { print("unregistered") }
        case "conflict":
            let base = try MCPPolicy.read().destination()
            let store = try MCPOutput(base,id:UUID(),managed:false)
            let file = store.url.appendingPathComponent("01.wav")
            let foreign = Data("keep".utf8)
            try foreign.write(to:file)
            var item = MCPItem(index:1,seed:"0")
            let src = root.appendingPathComponent("test.wav")
            try (WaveJoin.header(500)+Data(repeating:1,count:1000)).write(to:src)
            do { try store.publish(src,item:&item); fatalError() } catch {}
            guard try Data(contentsOf:file)==foreign else { exit(92) }
            try fm.removeItem(at:file)
            try fm.createSymbolicLink(at:file,withDestinationURL:src)
            do { try store.publish(src,item:&item); fatalError() } catch {}
            guard try WaveJoin.frames(src)==500 else { exit(93) }
            let link = root.appendingPathComponent("alias")
            try fm.createSymbolicLink(at:link,withDestinationURL:store.url)
            do { _ = try DirectoryGrant(link); fatalError() } catch {}
            print("PASS exclusive output and links")
        case "gui","busy":
            let app = Studio(executable:exe,defaults:.standard,vault:vault)
            app.autoHistory = false
            app.acceptPreflight()
            if argv[1]=="busy" {
                app.start(checkOnly:true)
                precondition(!app.busy && app.engineBusy && app.modelState == .ready)
                app.restoreModel(root,state:.valid)
                app.start(checkOnly:true)
                precondition(!app.busy && app.engineBusy && app.checked)
                print("PASS GUI busy check retains ready and valid")
                return
            }
            let grant = try MCPPolicy.read().voices.first!
            app.load(grant.audio,into:.voice)
            while !app.loading.isEmpty { try await Task.sleep(for:.milliseconds(20)) }
            app.script = "早上好。\n请进。"
            app.mode = 2
            app.levels = Mood.warm.levels!
            app.strength = 0.75
            app.seedText = "478"
            app.start()
            while app.busy { try await Task.sleep(for:.milliseconds(30)) }
            guard let url = app.output, !app.failed else { throw Failure(app.status) }
            try fm.copyItem(at:url,to:root.appendingPathComponent("gui.wav"))
            app.close {}
            print("PASS studio CLI synthesis")
        default: exit(64)
        }
    }
}
