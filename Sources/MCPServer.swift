import Foundation
import Darwin

// stdin and the dedicated protocol writer have bounded backpressure. MLX and
// framework messages can never be mistaken for JSON frames.
private final class MCPTransport: @unchecked Sendable {
    private let writer = DispatchQueue(label:"local.mcp.output")
    private let space = DispatchSemaphore(value:32)
    let output = dup(STDOUT_FILENO)
    static let limit = 131072

    init() {
        guard output >= 0, dup2(STDERR_FILENO,STDOUT_FILENO) >= 0 else { exit(74) }
        signal(SIGPIPE,SIG_IGN)
    }

    func read(_ receive:@escaping @MainActor @Sendable (Data?)->Void) {
        DispatchQueue.global(qos:.userInitiated).async {
            var data = Data(), overflow = false
            var buffer = [UInt8](repeating:0,count:8192)
            while true {
                let n = Darwin.read(STDIN_FILENO,&buffer,buffer.count)
                if n<0 && errno==EINTR { continue }
                if n<=0 { DispatchQueue.main.async { receive(nil) }; return }
                for byte in buffer.prefix(n) {
                    if byte==10 {
                        let frame = overflow ? Data() : data
                        DispatchQueue.main.sync { receive(frame) }
                        data.removeAll(keepingCapacity:true)
                        overflow = false
                    } else if data.count < Self.limit { data.append(byte) }
                    else { overflow = true }
                }
            }
        }
    }

    func send(_ value:JSONObject) {
        guard var bytes = try? JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes),
              bytes.count <= Self.limit, space.wait(timeout:.now()) == .success else { _exit(74) }
        bytes.append(10)
        let frame = bytes
        writer.async { [self] in
            defer { space.signal() }
            frame.withUnsafeBytes { p in
                var offset = 0
                while offset<p.count {
                    let n = Darwin.write(output,p.baseAddress!.advanced(by:offset),p.count-offset)
                    if n<0 && errno==EINTR { continue }
                    if n<=0 { _exit(74) }
                    offset += n
                }
            }
        }
    }
    func end() -> Never {
        let deadline = DispatchSemaphore(value:0)
        writer.async { deadline.signal() }
        _ = deadline.wait(timeout:.now()+0.25)
        exit(0)
    }
}

@MainActor final class MCPServer {
    private let pipe = MCPTransport()
    private let host = getppid()
    private var initialized = false
    private var ready = false
    private var closing = false
    private var jobs = [MCPJob]()
    private var maintenance = ContinuousClock.now

    static func serve() -> Never {
        umask(0o077)
        let server = MCPServer()
        server.pipe.read { frame in
            if let frame { server.handle(frame) }
            else { server.shutdown() }
        }
        Timer.scheduledTimer(withTimeInterval:0.1,repeats:true) { _ in
            MainActor.assumeIsolated { server.tick() }
        }
        RunLoop.main.run()
        exit(0)
    }
    private func shutdown() {
        closing = true
        for job in jobs { job.waiting = nil; job.cancel() }
        if jobs.allSatisfy(\.done) { pipe.end() }
    }
    private func tick() {
        if closing || host != getppid() { shutdown(); return }
        if ContinuousClock.now >= maintenance {
            maintenance = .now + .seconds(10)
            MCPTicket.reclaimAbandoned()
            MCPPolicy.expire()
            MCPOutput.rotate()
        }
        var first = true
        for job in jobs {
            if !job.done { job.tick(start:first) }
            if !job.done { first = false }
            if let waiter = job.waiting, job.done || ContinuousClock.now >= waiter.until {
                job.waiting = nil
                respond(waiter.rpc,job)
            }
        }
        while jobs.count>32, let index = jobs.firstIndex(where:{$0.done && $0.waiting==nil}) { jobs.remove(at:index) }
    }
    private func reply(_ id:Any,_ result:JSONObject) {
        pipe.send(["id":id,"jsonrpc":"2.0","result":result])
    }
    private func reject(_ id:Any,_ code:Int,_ reason:String) {
        pipe.send(["id":id,"jsonrpc":"2.0","error":["code":code,"message":reason]])
    }
    private func tool(_ id:Any,_ value:JSONObject, error:Bool = false) {
        guard let bytes = try? JSONSerialization.data(withJSONObject:value,options:.withoutEscapingSlashes), bytes.count < 55000 else {
            reject(id,-32603,"Response exceeds limit"); return
        }
        reply(id,["content":[["type":"text","text":String(decoding:bytes,as:UTF8.self)]],"structuredContent":value,"isError":error])
    }
    private func respond(_ id:Any,_ job:MCPJob) {
        let value = job.snapshot()
        tool(id,value,error:job.done && value["error"] != nil)
    }
    private func key(_ id:Any?) -> String? {
        if let s = id as? String, s.utf8.count<=128 { return "s"+s }
        if let n = id as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
           n.doubleValue.rounded()==n.doubleValue, abs(n.doubleValue)<=9007199254740991 { return "n"+String(n.int64Value) }
        return nil
    }

    private func handle(_ line:Data) {
        guard !closing else { return }
        guard let object = try? JSONSerialization.jsonObject(with:line,options:.fragmentsAllowed) else {
            reject(NSNull(),-32700,"Invalid JSON or frame too large"); return
        }
        guard let request = object as? JSONObject, request["jsonrpc"] as? String=="2.0",
              let method = request["method"] as? String else { reject(NSNull(),-32600,"Invalid request"); return }
        let params = (request["params"] ?? JSONObject()) as? JSONObject
        guard let id = request["id"] else {
            if method=="notifications/initialized", initialized { ready = true }
            if method=="notifications/cancelled", let key = key(params?["requestId"]),
               let job = jobs.first(where:{$0.waiting?.key==key}) {
                job.waiting = nil
                job.cancel()
            }
            return
        }
        guard let token = key(id), !jobs.contains(where:{$0.waiting?.key==token}) else {
            reject(NSNull(),-32600,"Invalid or duplicate request ID"); return
        }
        guard let params else { reject(id,-32602,"Invalid parameters"); return }
        if method=="initialize" {
            guard !initialized, params["protocolVersion"] is String, params["capabilities"] is JSONObject,
                  let client = params["clientInfo"] as? JSONObject, client["name"] is String, client["version"] is String else {
                reject(id,-32602,"Invalid initialization"); return
            }
            initialized = true
            reply(id,["protocolVersion":"2025-06-18","serverInfo":["name":"indextts-local","version":"1.0.0"],"capabilities":["tools":["listChanged":false]]])
            return
        }
        if method=="ping" { reply(id,[:]); return }
        guard ready else { reject(id,-32002,"Not initialized"); return }
        if method=="tools/list" { reply(id,["tools":Self.tools]); return }
        guard method=="tools/call" else { reject(id,-32601,"Unknown method"); return }
        guard let name = params["name"] as? String, let args = (params["arguments"] ?? JSONObject()) as? JSONObject,
              Self.tools.contains(where:{$0["name"] as? String==name}) else { reject(id,-32602,"Invalid tool or arguments"); return }
        let submitted = ContinuousClock.now
        do {
            if name=="get_job" || name=="cancel_job" {
                guard args.count==1, let s = args["job_id"] as? String else { throw MCPInputs.invalid }
                guard let job = jobs.first(where:{$0.id.uuidString==s}) else { throw MCPError("JOB_NOT_FOUND") }
                if name=="cancel_job" {
                    let accepted = job.cancel()
                    var value = job.snapshot()
                    value["cancel_accepted"] = accepted
                    if !accepted {
                        let code = job.done ? "JOB_FINISHED" : "CANCEL_PENDING"
                        value["cancel_error"] = code
                        if value["error"] == nil { value["error"] = code }
                    }
                    // The tool reports acceptance, independently of the synthesis result.
                    tool(id,value,error:!accepted)
                } else { respond(id,job) }
                return
            }
            let policy = try MCPPolicy.read()
            let model = Studio.embedded ? Studio.standard : UserDefaults.standard.url(forKey:"model") ?? Studio.standard
            if name=="health" {
                guard args.isEmpty else { throw MCPInputs.invalid }
                let ok = (try? ModelAudit.preflight(model,resources:Bundle.main.resourceURL!)) != nil
                tool(id,["enabled":policy.enabled,"preflight":ok,"busy":LocalLock()==nil,
                         "version":"1.0.0","model":"IndexTTS 2.0 FP32","steps":25,"tools":Self.tools.compactMap{$0["name"]}])
                return
            }
            guard policy.enabled else { throw MCPError("DISABLED") }
            if name=="list_voices" {
                guard args.isEmpty else { throw MCPInputs.invalid }
                let voices:[JSONObject] = policy.voices.filter(\.valid).map { v in
                    var entry:JSONObject = ["voice_id":v.id.uuidString,"name":v.label]
                    if let date = v.expiry { entry["expires_at"] = ISO8601DateFormatter().string(from:date) }
                    return entry
                }
                tool(id,["voices":voices])
                return
            }
            let (input,voice,wait) = try MCPInputs.parse(args,batch:name=="batch_synthesize",policy:policy,model:model)
            guard jobs.filter({!$0.done}).count < 3 else { throw MCPError("ENGINE_BUSY") }
            let job = try MCPJob(input,voice:voice,policy:policy,submitted:submitted)
            jobs.append(job)
            if wait==0 { respond(id,job) }
            else { job.waiting = (token,id,submitted + .seconds(wait)) }
            tick()
        } catch {
            tool(id,["status":"failed","error":(error as? MCPError)?.code ?? "STORAGE_ERROR"],error:true)
        }
    }

    static let tools: [JSONObject] = {
        let uuid:JSONObject = ["type":"string","format":"uuid"]
        let unit:JSONObject = ["type":"number","minimum":0,"maximum":1]
        func schema(_ name:String,_ description:String,_ properties:JSONObject = [:],_ required:[String] = []) -> JSONObject {
            ["name":name,"description":description,"inputSchema":["type":"object","properties":properties,"required":required,"additionalProperties":false] as JSONObject]
        }
        var result = [schema("health","本机启用、模型轻检、忙碌状态和能力"),schema("list_voices","仅列出工作台授权的音色")]
        let shared:JSONObject = ["voice_id":uuid,"seed":["type":"string","pattern":"^[0-9]{1,20}$","description":"UInt64 十进制字符串，省略自动生成"],
            "mood":["type":"string","enum":Mood.allCases.map(\.rawValue),"description":"与 levels 二选一"],
            "levels":["type":"array","items":unit,"minItems":8,"maxItems":8,"description":Mix.names.joined(separator:"、")],
            "strength":unit,"wait_seconds":["type":"integer","minimum":0,"maximum":120,"default":30,"description":"0 立即返回，异步查询须保持连接"]]
        var single = shared
        single["gap_ms"] = ["type":"integer","minimum":0,"maximum":1000,"default":220] as JSONObject
        single["text"] = ["type":"string","minLength":1,"maxLength":12000] as JSONObject
        var batch = shared
        batch["lines"] = ["type":"array","items":["type":"string","minLength":1,"maxLength":120] as JSONObject,"minItems":2,"maxItems":16] as JSONObject
        result.append(schema("synthesize","单篇分段并合并为本机 WAV",single,["voice_id","text"]))
        result.append(schema("batch_synthesize","同一音色逐条独立生成，每条限单行单段，种子逐条加一，可部分成功",batch,["voice_id","lines"]))
        result.append(schema("get_job","查询当前连接的任务和已发布文件",["job_id":uuid],["job_id"]))
        result.append(schema("cancel_job","取消当前连接的任务，保留已发布文件",["job_id":uuid],["job_id"]))
        return result
    }()
}
