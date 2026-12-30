import Foundation
import IndexTTS2Kit
import MLX

// One isolated worker per job. Only fixed labels and aggregate numbers leave it.
final class JobMeter {
    let enabled: Bool
    private let start = ProcessInfo.processInfo.systemUptime
    private var previous: Double
    private var values = [String:Double]()
    init(enabled: Bool) {
        self.enabled = enabled
        previous = start
        if enabled { StageTimer.shared.reset() }
    }
    func restart() { if enabled { previous = ProcessInfo.processInfo.systemUptime } }
    func lap(_ name: String) {
        guard enabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        values[name,default:0] += now-previous
        previous = now
    }
    func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        restart()
        defer { lap(name) }
        return try body()
    }
    private var auditFields = [String]()
    private var auditLines = [String]()
    func audit<T>(_ name: String,_ body: () throws -> T) rethrows -> T {
        guard enabled else { return try body() }
        let t = DispatchTime.now().uptimeNanoseconds
        defer { auditFields.append("\(name)=\((DispatchTime.now().uptimeNanoseconds-t)/1000)") }
        return try body()
    }
    func record(lanes: Int,samples: [ModelAudit.Sample]) {
        guard enabled else { return }
        auditFields.append("lanes=\(lanes)")
        let sorted = samples.sorted { $0.tag < $1.tag }
        for group in stride(from:0,to:sorted.count,by:4) {
            let fields = sorted[group..<min(group+4,sorted.count)].map {
                "\($0.tag).read=\($0.read/1000) \($0.tag).sha=\($0.sha/1000)"
            }
            auditLines.append("诊断 file_us "+fields.joined(separator:" "))
        }
    }
    func available() {
        if enabled && values["first"] == nil { values["first"] = ProcessInfo.processInfo.systemUptime-start }
    }
    func report() {
        guard enabled else { return }
        values["total"] = ProcessInfo.processInfo.systemUptime-start
        if !auditFields.isEmpty { Engine.status("诊断 verify_us "+auditFields.joined(separator:" ")) }
        for line in auditLines { Engine.status(line) }
        let stages = StageTimer.shared.measuredSeconds()
        for (key,name) in [("GPT AR","gpt"),("GPT latent + LR","latent"),("CFM","cfm"),("BigVGAN","vocoder")] {
            values[name] = stages[key]
        }
        let fields = values.keys.sorted().map { "\($0)=\(Int((values[$0]!*1000).rounded()))" }
        Engine.status("诊断 ms " + fields.joined(separator:" "))
        var usage = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to:&usage) {
            $0.withMemoryRebound(to:rusage_info_t?.self,capacity:1) {
                proc_pid_rusage(getpid(),RUSAGE_INFO_V4,$0)
            }
        }
        if rc == 0 {
            Engine.status("诊断 bytes mlxPeak=\(MLX.Memory.peakMemory) footprintPeak=\(usage.ri_lifetime_max_phys_footprint) rss=\(usage.ri_resident_size)")
        }
    }
}
