import Foundation

// Internal WAVs have the canonical 44-byte PCM header emitted by AudioIO.
enum WaveJoin {
    static let limit = 22050 * 3600
    static func frames(_ file: URL) throws -> Int {
        let bytes = try Stamp(file).size
        guard bytes > 44, bytes <= 44+limit*2, bytes%2 == 0 else { throw Failure("音频长度无效") }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        let frames = (bytes-44)/2
        guard try handle.read(upToCount:44) == header(frames) else { throw Failure("分段格式或长度不符") }
        return frames
    }
    static func header(_ frames:Int) -> Data {
        var data = Data("RIFF".utf8)
        func word(_ n:Int) { var value = UInt32(n).littleEndian; withUnsafeBytes(of:&value){ data.append(contentsOf:$0) } }
        word(36+2*frames)
        data.append(Data("WAVEfmt ".utf8))
        word(16); word(0x10001); word(22050); word(44100); word(0x100002)
        data.append(Data("data".utf8)); word(2*frames)
        return data
    }
}

struct WavePart: Sendable {
    let file: URL
    let stamp: Stamp
}

extension WaveJoin {
    static func assemble(_ parts: [WavePart], gap: Int, output: URL) throws -> Int {
        guard !parts.isEmpty, (0...1000).contains(gap) else { throw Failure("拼接参数无效") }
        let silence = gap*22050/1000
        var total = 0
        let sizes = try parts.enumerated().map { i,part in
            try Task.checkCancellation()
            guard part.stamp.matches(part.file) else { throw Failure("分段已变更") }
            let n = try frames(part.file)
            total += n + (i == 0 ? 0 : silence)
            guard total <= limit else { throw Failure("音频超过一小时，请分批生成") }
            return n
        }
        let tmp = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".part")
        defer { try? FileManager.default.removeItem(at:tmp) }
        try header(total).write(to:tmp,options:.withoutOverwriting)
        let out = try FileHandle(forWritingTo:tmp)
        defer { try? out.close() }
        try out.seekToEnd()
        let gapData = Data(count:silence*2)
        for (i,part) in parts.enumerated() {
            if i > 0 { try out.write(contentsOf:gapData) }
            let src = try FileHandle(forReadingFrom:part.file)
            defer { try? src.close() }
            try src.seek(toOffset:44)
            var remaining = sizes[i]*2
            while remaining > 0 {
                try Task.checkCancellation()
                guard let bytes = try src.read(upToCount:min(65536,remaining)), !bytes.isEmpty else { throw Failure("分段被截断") }
                try out.write(contentsOf:bytes)
                remaining -= bytes.count
            }
            guard part.stamp.matches(part.file) else { throw Failure("分段已变更") }
        }
        try out.close()
        try Task.checkCancellation()
        guard try frames(tmp) == total, renamex_np(tmp.path,output.path,UInt32(RENAME_EXCL)) == 0 else { throw Failure("无法提交拼接成品") }
        return total
    }
}
