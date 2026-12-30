import Foundation
import Darwin

// Compile only with Tests/MCPRevision.py. Run every operation in an isolated home.
@main enum MCPRevision {
    static let fm = FileManager.default
    static let home = fm.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
    static let wav = WaveJoin.header(22050)+Data(repeating:1,count:44100)

    static func worker(_ request:String) throws {
        let job = try JSONDecoder().decode(Job.self,from:Data(contentsOf:URL(fileURLWithPath:request)))
        try job.validate()
        func send(_ line:String) { FileHandle.standardOutput.write(Data((line+"\n").utf8)) }
        send(Stage.verifying)
        send(Stage.verified)
        if let r = job.series {
            let shelf = try r.shelf(for:job.output!)
            for i in 0..<2 {
                send("@begin \(r.id.uuidString) \(i)")
                try wav.write(to:shelf.appendingPathComponent("\(i).wav"),options:.withoutOverwriting)
                send("@ready \(r.id.uuidString) \(i) \(i).wav \(478+i)")
            }
        } else { try wav.write(to:job.output!,options:.withoutOverwriting) }
    }

    @MainActor static func boundary(_ clip:Clip,batch:Bool,action:String) async throws {
        try MCPPolicy.update { $0.enabled=true; $0.project=nil; $0.voices=[] }
        try MCPPolicy.grantTemporary([clip],lifetime:action=="expire" ? 1 : 7200)
        let p = try MCPPolicy.read(), voice = p.voices[0]
        let job = Job(model:home,voice:voice.audio,script:"一",seed:478,
                      series:batch ? SeriesRequest(moods:[],dialogue:["一","二"]) : nil)
        let run = try MCPJob(job,voice:voice,policy:p,submitted:.now)
        let folder = run.destination.url.appendingPathComponent(run.id.uuidString)
        let index = batch ? 1 : 0
        let target = folder.appendingPathComponent(batch ? "02.wav" : "01.wav")
        var hit = false
        run.beforePublication = { [weak run] i in
            guard i==index else { return }
            precondition(!hit)
            hit = true
            switch action {
            case "revoke": try! MCPPolicy.update { $0.voices=[] }
            case "interrupt": try! run!.ticket!.state.interrupt()
            case "switch": try! MCPPolicy.update { $0.project=try DirectoryGrant(home) }
            case "expire": Thread.sleep(until:voice.expiry!.addingTimeInterval(0.01))
            case "output":
                // Cause a real exclusive create/rename failure.
                try! fm.createDirectory(at:batch ? target : folder,withIntermediateDirectories:false)
            default: fatalError()
            }
        }
        run.tick(start:true)
        let deadline = ContinuousClock.now + .seconds(6)
        while !run.done {
            if ContinuousClock.now > deadline { run.cancel(); throw Failure("worker timeout") }
            try await Task.sleep(for:.milliseconds(10))
        }
        let reply = run.snapshot()
        let status = action=="output" ? "failed" : "cancelled"
        let reason = action=="output" ? "OUTPUT_ERROR" : action=="interrupt" ? "JOB_CANCELLED" : "AUTH_REVOKED"
        precondition(hit && reply["status"] as? String==status && reply["error"] as? String==reason)
        precondition(run.complete==index && (try? Data(contentsOf:target))==nil)
        let items = reply["items"] as! [JSONObject]
        precondition(items[index]["error"] as? String==reason && items[index]["path"]==nil)
        if batch {
            let bytes = try Data(contentsOf:folder.appendingPathComponent("01.wav"))
            let result = try JSONDecoder().decode(MCPManifest.self,from:Data(contentsOf:folder.appendingPathComponent("manifest.json")))
            precondition(bytes==wav && result.status==status && result.items[0].status=="completed" && result.error==reason)
        } else if action != "output" { precondition(!fm.fileExists(atPath:folder.path)) }
        print("PASS publication",batch ? "batch" : "single",action,status,reason,"retained",index)
    }

    @MainActor static func main() async throws {
        guard let isolated = ProcessInfo.processInfo.environment["INDEXTTS_ISOLATED_HOME"],
              home.path==URL(fileURLWithPath:isolated).resolvingSymlinksInPath().path, fm.fileExists(atPath:home.appendingPathComponent(".mcp-test").path) else { exit(90) }
        let op = CommandLine.arguments[1]
        if op=="--job" { try worker(CommandLine.arguments[2]); return }
        if op=="maintain" { MCPPolicy.expire(); return }
        if op=="retire" || op=="expire" {
            MCPPolicy.afterPolicyCommit = { raise(SIGSTOP) }
            if op=="retire" { try MCPPolicy.update { $0.voices.removeFirst() } }
            else { MCPPolicy.expire() }
            exit(91)
        }
        if op=="live" {
            let p = try MCPPolicy.read()
            precondition(!p.voices.isEmpty && p.voices.allSatisfy(\.valid))
            return
        }
        let src = home.appendingPathComponent("fixture.wav")
        let clip = try AudioFiles.inspect(src,reference:true)
        switch op {
        case "many": try MCPPolicy.grantTemporary(Array(repeating:clip,count:3))
        case "commit":
            try MCPPolicy.update { _ in }
            MCPPolicy.afterPolicyCommit = { raise(SIGSTOP) }
            try MCPPolicy.grantTemporary([clip])
            exit(91)
        case "legacy":
            // A v1-style temporary grant with no intent on disk.
            let id = UUID()
            try MCPPolicy.update { p in
                let file = LocalLock.runtime.appendingPathComponent(id.uuidString+".wav")
                try wav.write(to:file,options:.withoutOverwriting)
                p.voices.append(VoiceGrant(id:id,library:nil,label:"测试",expiry:Date().addingTimeInterval(0.6),stamp:try Stamp(file)))
            }
        case "boundary":
            for batch in [false,true] {
                for action in ["revoke","expire","interrupt","switch","output"] {
                    try await boundary(clip,batch:batch,action:action)
                }
            }
            let out = try MCPOutput(DirectoryGrant(home),id:UUID(),managed:false)
            var item = MCPItem(index:1,seed:"478")
            var staged = false
            do {
                try out.publish(src,item:&item) {
                    let names = try fm.contentsOfDirectory(atPath:out.url.path)
                    staged = names.count==1 && names[0].hasPrefix(".")
                    throw MCPError("AUTH_REVOKED")
                }
                fatalError("published after revoke")
            } catch let error as MCPError { precondition(error.code=="AUTH_REVOKED") }
            let remaining = try fm.contentsOfDirectory(atPath:out.url.path)
            precondition(staged && remaining.isEmpty && item.file==nil)
            print("PASS revoke after staging before rename, no WAV or hidden file")
        default: exit(92)
        }
    }
}
