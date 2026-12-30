import Foundation

typealias JSONObject = [String:Any]

enum MCPInputs {
    static let invalid = MCPError("INVALID_ARGUMENT")
    static func number(_ value:Any?, limit:Double = 1) throws -> Double {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite, (0...limit).contains(n.doubleValue) else { throw invalid }
        return n.doubleValue
    }
    static func integer(_ value:Any?, limit:Int) throws -> Int {
        let n = try number(value,limit:Double(limit))
        guard n.rounded()==n else { throw invalid }
        return Int(n)
    }
    static func parse(_ args:JSONObject,batch:Bool,policy:MCPPolicy,model:URL) throws -> (Job,VoiceGrant,Int) {
        let key = batch ? "lines" : "text"
        guard Set(args.keys).isSubset(of:[key,"voice_id","mood","levels","strength","seed","gap_ms","wait_seconds"]),
              let voiceID = args["voice_id"] as? String else { throw invalid }
        guard let voice = policy.voices.first(where:{ $0.id.uuidString == voiceID }), voice.valid else {
            throw MCPError("VOICE_UNAUTHORIZED")
        }
        let texts:[String]
        if batch {
            guard let lines = args[key] as? [String], SeriesRequest.dialogueIssue(lines)==nil, args["gap_ms"]==nil else { throw invalid }
            texts = lines
        } else {
            guard let text = args[key] as? String, Script.issue(text)==nil else { throw invalid }
            texts = [text]
        }
        let levels:[Float]?
        if let manual = args["levels"] {
            guard args["mood"]==nil, let vector = manual as? [Any], vector.count==8 else { throw invalid }
            levels = try vector.map { Float(try number($0)) }
        } else {
            guard let raw = (args["mood"] ?? "natural") as? String, let mood = Mood(rawValue:raw) else { throw invalid }
            levels = mood.levels
        }
        let seed:UInt64
        if let value = args["seed"] {
            guard let s = value as? String, (1...20).contains(s.utf8.count),
                  s.utf8.allSatisfy({ (48...57).contains($0) }), let n = UInt64(s) else { throw invalid }
            seed = n
        } else { seed = .random(in:0...UInt64.max) }
        let strength = try number(args["strength"] ?? 1)
        let gap = try integer(args["gap_ms"] ?? 220,limit:1000)
        let wait = try integer(args["wait_seconds"] ?? 30,limit:120)
        let audio = try AudioFiles.open(voice.audio)
        let span = Span(start:0,end:Double(audio.length)/audio.processingFormat.sampleRate)
        guard voice.valid, span.referenceOK else { throw MCPError("VOICE_UNAUTHORIZED") }
        let job = Job(model:model,voice:voice.audio,strength:Float(strength),levels:levels,script:texts[0],
                      gap:gap,seed:seed,voiceSpan:span,voiceStamp:voice.stamp,
                      series:batch ? SeriesRequest(moods:[],dialogue:texts) : nil)
        return (job,voice,wait)
    }
}

// All state changes and worker events are serialized on the server main actor.
// Only the library's cropped WAV or an explicitly granted private copy can enter a job.
@MainActor final class MCPJob {
    let submitted: ContinuousClock.Instant
    let id: UUID
    let revision: UUID
    let voice: VoiceGrant
    let destination: DirectoryGrant
    let managed: Bool
    var ticket: MCPTicket?
    private var job: Job?
    private var batch: SeriesRun?
    private var output:MCPOutput?
    private var folder:URL?
    private var busyReply = false
    private var modelFailed = false
    private var stopReason:String?
    private var manifest:MCPManifest
    private(set) var child:Worker?
    var waiting: (key:String, rpc:Any, until:ContinuousClock.Instant)?
    var done: Bool { ticket == nil }
    var queued: Bool { manifest.status=="queued" }
    var complete: Int { manifest.items.filter { $0.file != nil }.count }

    init(_ input:Job, voice:VoiceGrant, policy:MCPPolicy, submitted:ContinuousClock.Instant) throws {
        self.submitted = submitted
        self.voice = voice
        self.revision = policy.revision
        destination = try policy.destination()
        managed = policy.project==nil
        let ticket = try MCPTicket.reserve()
        id = ticket.id
        self.ticket = ticket
        let dir = ticket.folder.appendingPathComponent("task")
        try LocalLock.directory(dir)
        var job = input
        job.output = dir.appendingPathComponent("result.wav")
        try job.validate()
        self.job = job
        if job.series != nil { batch = try SeriesRun(job,work:dir,persist:false) }
        manifest = MCPManifest(job_id:ticket.id,items:(0..<(job.series?.dialogue?.count ?? 1)).map {
            MCPItem(index:$0+1,seed:String((input.seed ?? 0) &+ UInt64($0)))
        })
    }

    func snapshot() -> JSONObject {
        var result:JSONObject = ["job_id":id.uuidString,"status":manifest.status,"completed":complete,"total":manifest.items.count]
        if let error = manifest.error ?? stopReason { result["error"] = error }
        if !done { result["retry_after_ms"] = 500 }
        if let folder { result["manifest"] = folder.appendingPathComponent("manifest.json").path }
        result["items"] = manifest.items.map { item -> JSONObject in
            var row:JSONObject = ["index":item.index,"status":item.status,"seed":item.seed]
            if let file = item.file, let folder {
                row["path"] = folder.appendingPathComponent(file).path
                row["duration"] = item.duration
                row["sha256"] = item.sha256
            }
            if let error = item.error { row["error"] = error }
            return row
        }
        return result
    }

    private func phase(_ name:String) {
        manifest.status = name
        try? ticket?.set(name)
    }
    func authorizationError() -> String? {
        guard let ticket else { return nil }
        if FileManager.default.fileExists(atPath:ticket.state.cancel.path) { return "JOB_CANCELLED" }
        guard let policy = try? MCPPolicy.read(), policy.enabled, policy.revision==revision,
              policy.voices.contains(where:{$0.id==voice.id}), voice.valid else { return "AUTH_REVOKED" }
        return nil
    }
    func tick(start:Bool) {
        guard !done, stopReason==nil else { return }
        if let reason = authorizationError() { cancel(reason); return }
        guard queued, child==nil else { return }
        if ContinuousClock.now >= submitted + .seconds(60) { finish("ENGINE_BUSY"); return }
        guard start, LocalLock() != nil, let job, let dir = ticket?.folder else { return }
        let request = dir.appendingPathComponent("job.json")
        do { try JSONEncoder().encode(job).write(to:request,options:.atomic) }
        catch { finish("STORAGE_ERROR"); return }
        let worker = Worker(watchParent:true)
        busyReply = false
        child = worker
        worker.start(executable:Bundle.main.executableURL!,request:request) { [weak self] line in
            guard let self, self.child === worker, self.stopReason==nil else { return }
            if line == "@received" { try? FileManager.default.removeItem(at:request); return }
            self.receive(line)
        } completion: { [weak self] result in
            guard let self, self.child === worker else { return }
            self.child = nil
            if let reason = self.stopReason ?? self.authorizationError() { self.finish(reason); return }
            if self.busyReply && result.safeToClean { return }
            if self.modelFailed { self.finish("MODEL_INVALID"); return }
            if self.batch == nil, result.success, let file = job.output {
                guard self.publish(file,0) else { return }
            }
            let incomplete = self.batch.map { $0.next != $0.count } ?? false
            self.finish(result.success && !incomplete ? nil : "GENERATION_FAILED")
        }
    }

    private func receive(_ line:String) {
        if line=="@busy" { busyReply = true; return }
        if line==Stage.failed { modelFailed = true; return }
        if line==Stage.verifying { phase("verifying"); return }
        if line==Stage.verified {
            phase("generating")
            if batch==nil { manifest.items[0].status="generating" }
            return
        }
        guard let run = batch, line.hasPrefix("@") else { return }
        let i = run.next
        run.receive(line)
        guard !run.protocolError, manifest.items.indices.contains(i) else { cancel("PROTOCOL_ERROR"); return }
        if let current = run.current { manifest.items[current].status = "generating" }
        if let take = run.takes[i], take.valid {
            manifest.items[i].seed = String(take.seed)
            publish(take.url,i)
        } else if run.errors[i] != nil {
            manifest.items[i].status = "failed"
            manifest.items[i].error = line.hasSuffix(" tokens") ? "TOKEN_LIMIT" : line.hasSuffix(" text") ? "INVALID_TEXT" : "AUDIO_FAILED"
            do { try output?.save(manifest) } catch { cancel("OUTPUT_ERROR") }
        }
    }

    #if MCP_TESTS
    var beforePublication: ((Int) -> Void)?
    #endif
    // The last check also covers revocation while hashing or staging a large WAV.
    // Both single-file completion and batch events use the same failure mapping.
    @discardableResult private func publish(_ url:URL,_ index:Int) -> Bool {
        func authorize() throws {
            if let reason = authorizationError() { throw MCPError(reason) }
        }
        do {
            #if MCP_TESTS
            beforePublication?(index)
            #endif
            try authorize()
            if output == nil { output = try MCPOutput(destination,id:id,managed:managed) }
            guard let output else { throw MCPError("OUTPUT_ERROR") }
            try output.publish(url,item:&manifest.items[index],beforeCommit:authorize)
            folder = output.url
            try output.save(manifest)
            return true
        } catch {
            switch (error as? MCPError)?.code {
            case "AUTH_REVOKED": cancel("AUTH_REVOKED")
            case "JOB_CANCELLED": cancel()
            default: cancel("OUTPUT_ERROR")
            }
            return false
        }
    }

    @discardableResult func cancel(_ reason:String = "JOB_CANCELLED") -> Bool {
        guard !done, stopReason==nil else { return false }
        stopReason = reason
        if let child { phase("cancelling"); child.cancel() }
        else { finish(reason) }
        return true
    }

    private func finish(_ error:String?) {
        let cancelled = error=="JOB_CANCELLED" || error=="AUTH_REVOKED"
        manifest.error = error
        manifest.status = cancelled ? "cancelled" : error != nil || complete==0 ? "failed" :
            complete==manifest.items.count ? "completed" : "partial"
        for i in manifest.items.indices where manifest.items[i].file==nil && manifest.items[i].error==nil {
            manifest.items[i].status = cancelled ? "cancelled" : "failed"
            manifest.items[i].error = error ?? "GENERATION_FAILED"
        }
        do { try output?.save(manifest) }
        catch { manifest.error="OUTPUT_ERROR"; manifest.status="failed" }
        output = nil
        batch = nil
        job = nil
        ticket = nil
        if managed && complete>0 { MCPOutput.rotate() }
    }
}
