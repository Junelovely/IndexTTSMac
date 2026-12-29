import Foundation
import CryptoKit

@main enum DownloadTests {
    static func main() async throws {
        let args = CommandLine.arguments, root = URL(fileURLWithPath:args[1])
        let payload = Data((0..<1310720).map { UInt8($0%251) })
        let hash = SHA256.hash(data:payload).map { String(format:"%02x",$0) }.joined()
        let cache = root.appendingPathComponent(".IndexTTSMac-Downloads")
        let part = cache.appendingPathComponent(hash+".part")
        let final = root.appendingPathComponent("file")
        let fm = FileManager.default
        let mode = args[3]
        let source = ModelSource(sha:hash,size:payload.count,url:URL(string:args[2]+"/"+mode)!,first:nil,full:nil)
        let asset = ModelAsset(name:"file",sha:hash,size:payload.count,inputs:[source],header:nil,parts:nil)
        func run() async throws {
            try await ModelInstaller.install([asset],at:root) { _ in }
        }
        if mode == "pause" {
            let t = Task { try await run() }
            for _ in 0..<250 {
                if let length = try? part.resourceValues(forKeys:[.fileSizeKey]).fileSize, length > 32768 { break }
                try await Task.sleep(nanoseconds:20_000_000)
            }
            do { try await run(); fatalError("missing directory lock") } catch is Failure {}
            t.cancel()
            do { try await t.value; fatalError("missing cancellation") } catch is CancellationError {}
            let prefix = try Data(contentsOf:part)
            precondition(prefix.count > 0 && prefix.count < payload.count && payload.starts(with:prefix))
            precondition(!fm.fileExists(atPath:final.path))
        } else if ["resume","ignore"].contains(mode) {
            try await run()
            let actual = try Data(contentsOf:final)
            precondition(actual == payload && !fm.fileExists(atPath:part.path))
            try await run()
        } else {
            do { try await run(); fatalError("expected refusal: "+mode) } catch is Failure {}
            if mode == "corrupt" { precondition(!fm.fileExists(atPath:part.path)) }
        }
        print("PASS",mode)
    }
}
