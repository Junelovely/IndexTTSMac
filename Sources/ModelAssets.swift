import Foundation
import CryptoKit
import Darwin

struct ModelSource: Decodable, Sendable {
    let sha: String
    let size: Int
    let url: URL
    let first: Int?
    let full: Int?
    func range(from offset: Int) -> String? {
        if let first { return "bytes=\(first+offset)-\(first+size-1)" }
        return offset > 0 ? "bytes=\(offset)-" : nil
    }
}

struct ModelAsset: Decodable, Sendable {
    let name: String
    let sha: String
    let size: Int
    let inputs: [ModelSource]
    let header: String?
    let parts: [[Int]]?

    static func read(_ folder: URL) throws -> [Self] {
        let list = try JSONDecoder().decode([Self].self, from: Data(contentsOf:folder.appendingPathComponent("ModelPlan.json")))
        var manifest = [String:String]()
        for group in ["main","converted"] {
            let text = try String(contentsOf:folder.appendingPathComponent(group+".sha256"),encoding:.utf8)
            for line in text.split(separator:"\n") {
                let fields = line.split(separator:" ")
                guard fields.count == 2 else { throw Failure("模型清单损坏") }
                manifest[String(fields[1])] = String(fields[0])
            }
        }
        guard list.count == 11, manifest.count == 11, Set(list.map(\.name)).count == 11,
              list.allSatisfy({ item in
                  manifest[item.name] == item.sha && !item.name.contains("/") && item.size > 0 &&
                  !item.inputs.isEmpty && item.inputs.allSatisfy {
                      $0.url.scheme == "https" && $0.url.host == "huggingface.co" &&
                      $0.size > 0 && $0.sha.count == 64 && $0.sha.allSatisfy(\.isHexDigit)
                  }
              }) else { throw Failure("下载清单与模型版本不符") }
        return list
    }

    static func digest(_ url: URL) throws -> String {
        let f = try FileHandle(forReadingFrom:url)
        defer { try? f.close() }
        var hash = SHA256()
        while let data = try f.read(upToCount:4*1024*1024), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data:data)
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }

    // Pinned byte layouts only. No Python interpreter, pickle execution or dynamic code.
    // Each row is [input, offset, bytes, channels, kernel, optional scale offset, row length].
    func assemble(_ inputs: [URL], into output: FileHandle) throws {
        guard let header, let parts, !parts.isEmpty else { throw Failure("缺少转换参数") }
        var length = UInt64(header.utf8.count).littleEndian
        try output.write(contentsOf:withUnsafeBytes(of:&length) { Data($0) })
        try output.write(contentsOf:Data(header.utf8))
        let files = try inputs.map { try FileHandle(forReadingFrom:$0) }
        defer { for f in files { try? f.close() } }
        for row in parts {
            try Task.checkCancellation()
            guard (row.count == 5 || row.count == 7), row.allSatisfy({ $0 >= 0 }),
                  files.indices.contains(row[0]), row[2] > 0, row[2] % 4 == 0,
                  row[3] > 0, row[4] > 0 else { throw Failure("无效的张量布局") }
            let file = files[row[0]], bytes = row[2], channels = row[3], width = row[4]
            try file.seek(toOffset:UInt64(row[1]))
            if channels == 1 && row.count == 5 {
                var remaining = bytes
                while remaining > 0 {
                    try Task.checkCancellation()
                    let block = try read(file,min(remaining,4*1024*1024))
                    try output.write(contentsOf:block)
                    remaining -= block.count
                }
                continue
            }
            let data = try read(file,bytes)
            var values = data.withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
            if row.count == 7 {
                let n = row[6]
                guard (n == 8 || n == 1024) && values.count % n == 0 else { throw Failure("无效的归一化维度") }
                try file.seek(toOffset:UInt64(row[5]))
                let scales = try read(file,values.count / n * 4).withUnsafeBytes { Array($0.bindMemory(to:Float.self)) }
                for i in scales.indices {
                    let offset = i*n
                    let norm = Self.squares(values,offset,n).squareRoot() + 1e-8
                    for j in offset..<(offset+n) { values[j] = scales[i] * (values[j] / norm) }
                }
            }
            if channels > 1 {
                let step = channels*width
                guard values.count % step == 0 else { throw Failure("无效的卷积参数") }
                var moved = [Float](repeating:0,count:values.count)
                for base in stride(from:0,to:values.count,by:step) {
                    for k in 0..<width {
                        for c in 0..<channels { moved[base+k*channels+c] = values[base+c*width+k] }
                    }
                }
                values = moved
            }
            try values.withUnsafeBytes { try output.write(contentsOf:Data($0)) }
        }
        guard try output.offset() == UInt64(size) else { throw Failure("转换结果长度不符") }
    }

    private func read(_ file: FileHandle, _ count: Int) throws -> Data {
        guard let block = try file.read(upToCount:count), block.count == count else { throw Failure("模型源文件不完整") }
        return block
    }

    // Reproduce the FP32 pairwise reduction order of the reference conversion.
    private static func squares(_ x: [Float], _ offset: Int, _ count: Int) -> Float {
        if count > 128 {
            return squares(x,offset,count/2) + squares(x,offset+count/2,count/2)
        }
        var v = [Float](repeating:0,count:8)
        for j in 0..<count {
            let y = x[offset+j]
            v[j%8] += y*y
        }
        return ((v[0]+v[1])+(v[2]+v[3])) + ((v[4]+v[5])+(v[6]+v[7]))
    }
}
