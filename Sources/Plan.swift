import Foundation
import CryptoKit
#if canImport(IndexTTS2Kit)
import IndexTTS2Kit
#endif

struct Segment: Sendable {
    let text: String
    let pieces: [String]?
    var size: Int { pieces?.count ?? text.count }
}

enum Plan {
    static func verifiedTokenizer(_ folder: URL) throws -> TextTokenizer {
        let url = folder.appendingPathComponent("tokenizer.model")
        guard try url.resourceValues(forKeys:[.fileSizeKey]).fileSize == 475997 else {
            throw Failure("分词器文件不完整")
        }
        let data = try Data(contentsOf:url)
        let hash = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard hash == "b2a5ce8090d32da3642cc4f81fdc996376bc6dd3f4cd5e3d165f71120d9f2bc8" else {
            throw Failure("分词器版本不匹配")
        }
        return try TextTokenizer(modelPath:url)
    }

    // Cut the exact token stream once. The engine consumes these pieces directly,
    // including boundary markers, without a second normalization or tokenization.
    static func rows(_ script: String, limit: Int, tokenizer: TextTokenizer?) throws -> [Segment] {
        if let issue = Script.issue(script) { throw Failure(issue) }
        guard (32...180).contains(limit) else { throw Failure("每段词元上限应在 32 到 180 之间") }
        var rows = [Segment]()
        for line in Script.normalize(script).split(whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            let text = String(line).trimmingCharacters(in:.whitespaces)
            guard text.rangeOfCharacter(from:.letters) != nil else { continue }
            guard let tokenizer else {
                rows += Script.split(text,limit:max(16,limit/2)).map { Segment(text:$0,pieces:nil) }
                continue
            }
            let tokens = tokenizer.tokenize(text)
            var start = 0
            while start < tokens.count {
                let cap = min(tokens.count,start+limit)
                var end = cap
                if cap < tokens.count {
                    let lower = start + limit/3
                    let candidates = (lower..<cap).reversed()
                    func cut(_ punctuation: String) -> Int? {
                        candidates.first { i in
                            guard let last = tokens[i].last, punctuation.contains(last) else { return false }
                            return true
                        }.map { $0+1 }
                    }
                    end = cut(".!?。！？") ?? cut(",;:，、") ??
                        candidates.first(where:{ tokens[$0].hasPrefix("▁") }) ?? cap
                    // Keep terminal punctuation with the last spoken token.
                    if tokens.count-end <= limit,
                       !tokens[end...].contains(where:{ $0.rangeOfCharacter(from:.letters) != nil }),
                       let spoken = tokens[start..<end].lastIndex(where:{ $0.rangeOfCharacter(from:.letters) != nil }),
                       spoken > start {
                        end = spoken
                    }
                    if end > start+1 && tokens[end-1] == "▁" { end -= 1 }
                }
                let pieces = Array(tokens[start..<end])
                let display = pieces.joined().replacingOccurrences(of:"▁",with:" ")
                    .trimmingCharacters(in:.whitespaces)
                    .replacingOccurrences(of:#"(?<=[\p{Han}]) (?=[\p{Han},.!?])"#,with:"",options:.regularExpression)
                guard display.rangeOfCharacter(from:.letters) != nil else {
                    throw Failure("分段后出现仅含符号的片段，请精简连续标点或调整上限")
                }
                rows.append(Segment(text:display,pieces:pieces))
                start=end
            }
        }
        guard !rows.isEmpty else { throw Failure("请输入可朗读的稿件") }
        return rows
    }
}
