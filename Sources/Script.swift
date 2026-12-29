import Foundation

enum Script {
    static func issue(_ input: String) -> String? {
        if input.count > 12000 { return "稿件超过 12000 字，请分批生成" }
        guard input.rangeOfCharacter(from: .letters) != nil ||
              input.range(of: #"[0-9０-９]"#, options: .regularExpression) != nil else {
            return "请输入包含文字或数字的稿件"
        }
        return nil
    }

    static func normalize(_ input: String) -> String {
        var text = input
            .replacingOccurrences(of: "\r\n", with: "\n")
        let formatter = NumberFormatter()
        formatter.numberStyle = .spellOut
        formatter.locale = Locale(identifier: "zh_CN")
        let numbers = Array("零一二三四五六七八九")
        func digits(_ s: String) -> String {
            String(s.compactMap { $0.wholeNumberValue.map { numbers[$0] } })
        }
        func read(_ s: String, money: Bool = false) -> String {
            let a = s.components(separatedBy: ".")
            let n = a[0]
            let whole = n.count > (money ? 15 : 9) || (n.count > 1 && n.first == "0")
                ? digits(n) : formatter.string(from: NSNumber(value: Int(n) ?? 0)) ?? n
            return whole + (a.count == 2 ? "点" + digits(a[1]) : "")
        }
        func replace(_ pattern: String, _ body: ([String]) -> String) {
            let re = try! NSRegularExpression(pattern: pattern)
            let original = text as NSString
            for m in re.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
                let parts = (0..<m.numberOfRanges).map { i in
                    m.range(at: i).location == NSNotFound ? "" : original.substring(with: m.range(at: i))
                }
                text = (text as NSString).replacingCharacters(in: m.range, with: body(parts))
            }
        }
        // Strip only ASCII group separators before folding full-width punctuation.
        replace(#"(?<![0-9,])[0-9]{1,3}(?:,[0-9]{3})+(?![0-9])"#) {
            $0[0].replacingOccurrences(of: ",", with: "")
        }
        text = text.folding(options: .widthInsensitive, locale: nil)
        replace(#"(?<![0-9])([0-9]{4})[-/.年]([0-9]{1,2})[-/.月]([0-9]{1,2})[日号]?(?![0-9])"#) {
            digits($0[1]) + "年" + read(String(Int($0[2])!)) + "月" + read(String(Int($0[3])!)) + "日"
        }
        replace(#"([0-9]{4})年"#) { digits($0[1]) + "年" }
        replace(#"([¥$])[ \t]*([0-9]+(?:\.[0-9]+)?)(?:元)?"#) { read($0[2], money: true) + ($0[1] == "$" ? "美元" : "元") }
        replace(#"(-?)([0-9]+(?:\.[0-9]+)?)%"#) { ($0[1].isEmpty ? "" : "负") + "百分之" + read($0[2]) }
        replace(#"([0-9]+(?:\.[0-9]+)?)元"#) { read($0[1], money: true) + "元" }
        replace(#"(?<![0-9:])([01]?[0-9]|2[0-3]):([0-5][0-9])(?::([0-5][0-9]))?(?![0-9:])"#) { fields in
            let hour = read(String(Int(fields[1])!)) + "点"
            let minute = fields[2], second = fields[3]
            if second.isEmpty { return hour + (minute == "00" ? "整" : read(minute) + "分") }
            return hour + (minute == "00" ? "零" : read(minute)) + "分"
                + (second == "00" ? "零" : read(second)) + "秒"
        }
        replace(#"(?<![0-9A-Za-z])-(?=[0-9])"#) { _ in "负" }
        replace(#"[0-9]+(?:\.[0-9]+)?"#) { read($0[0]) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func split(_ text: String, limit: Int = 55) -> [String] {
        var pending = "", result = [String]()
        let breaks = "。！？!?；;…"
        func flush() {
            let line = pending.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.rangeOfCharacter(from: .letters) != nil { result.append(line) }
            pending = ""
        }
        for ch in text {
            if ch.isNewline { flush(); continue }
            if pending.count >= limit {
                if let idx = pending.lastIndex(where: { "，,、：: ".contains($0) }),
                   pending.distance(from: pending.startIndex, to: idx) >= limit/3 {
                    let tail = String(pending[pending.index(after: idx)...])
                    pending = String(pending[...idx])
                    flush()
                    pending = tail
                } else { flush() }
            }
            pending.append(ch)
            if breaks.contains(ch) && pending.count >= 28 { flush() }
        }
        flush()
        return result
    }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Mix {
    static func percent(_ value: Float) -> Int { Int((value*100).rounded()) }
    static let names = ["喜悦", "愤怒", "悲伤", "恐惧", "厌恶", "低落", "惊讶", "平静"]
    static let counts = [3,17,2,8,4,5,10,24]

    static func weights(_ levels: [Float], strength: Float) -> ([Float],Float) {
        let sum = levels.reduce(0,+)
        let effective = levels.map { $0 / max(sum,1) * strength }
        return (effective,max(0,1-min(1,sum)*strength))
    }

    // SplitMix64. Store local indices as well as the seed in each random job.
    static func rows(seed: UInt64) -> [Int] {
        var state = seed
        return counts.map { n in
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return Int((z ^ (z >> 31)) % UInt64(n))
        }
    }
    static func validRows(_ rows:[Int]) -> Bool {
        rows.count == counts.count && zip(rows,counts).allSatisfy { (0..<$1).contains($0) }
    }

    // Select one style-nearest prototype in each emotion class, as in infer_v2.
    static func blend(_ levels: [Float], voice: [Float], styles: [Float], bank: [Float], strength: Float = 1, rows: [Int]? = nil) throws -> ([Float], Float) {
        guard rows.map(validRows) ?? true, (0...1).contains(strength), levels.count == 8, levels.allSatisfy({ (0...1).contains($0) }),
              voice.count == 192, styles.count == 73*192, bank.count == 73*1280 else {
            throw Failure("情绪矩阵尺寸或强度错误")
        }
        let (effective,residual) = weights(levels,strength:strength)
        var offset = 0, result = [Float](repeating: 0, count: 1280)
        for (index, count) in counts.enumerated() {
            var best = -Float.infinity, chosen = offset
            for row in offset..<(offset+count) {
                var dot: Float = 0, norm: Float = 0
                for j in 0..<192 {
                    let x = styles[row*192+j]
                    dot += x*voice[j]
                    norm += x*x
                }
                // Voice norm is constant across all candidates.
                let score = dot / max(norm.squareRoot(), 1e-8)
                if score > best { best = score; chosen = row }
            }
            if let rows { chosen = offset + rows[index] }
            for j in 0..<1280 { result[j] += effective[index] * bank[chosen*1280+j] }
            offset += count
        }
        return (result,residual)
    }
}
