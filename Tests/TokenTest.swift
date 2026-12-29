import Foundation
@main enum TokenTest {
    static func main() throws {
        let path = URL(fileURLWithPath:CommandLine.arguments[1])
        let sp = try UnigramTokenizer(modelPath:path)
        precondition(sp.vocabSize == 12000 && sp.pieceToId("<unk>") == 2)
        let tokenizer = try TextTokenizer(modelPath:path)
        // Reference IDs generated independently with SentencePieceProcessor.
        let cases = [
            ("你好，欢迎收听。",[10201,208,10201,1260,10202,10201,2860,10201,5928,10201,2370,10201,708,10203]),
            ("二零二六年，AI 配音",[10201,83,10201,6500,10201,83,10201,380,10201,1698,10202,10304,10299,10201,6092,10201,6569]),
            ("Welcome to Index TTS",[11223,10207,11963,10201,10224,10224,10208])
        ]
        for (s,expected) in cases {
            let ids = tokenizer.convertTokensToIds(tokenizer.tokenize(s))
            guard ids == expected else { throw NSError(domain:"Tokenizer \(s) \(ids)",code:1) }
        }
        let mixed = tokenizer.tokenize(String(repeating:"AI test-中文，日期。",count:30))
        let parts = tokenizer.splitSegments(mixed,maxTokensPerSegment:120)
        precondition(parts.flatMap{$0} == mixed && parts.allSatisfy{ $0.count <= 120 })
        let verified = try Plan.verifiedTokenizer(path.deletingLastPathComponent())
        let text = String(repeating:"AI 播报，明天降温。请携带雨伞！",count:10) + "\n你好，欢迎收听。"
        let all = Script.normalize(text).split(whereSeparator: \.isNewline).flatMap { verified.tokenize(String($0)) }
        for cap in [32,61,120,180] {
            let exact = try Plan.rows(text,limit:cap,tokenizer:verified)
            precondition(exact.flatMap{$0.pieces!} == all)
            precondition(exact.allSatisfy{$0.size <= cap} && exact.last?.size == 14)
            print("PASS · 预览与推理共用分段",cap,exact.map(\.size))
        }
        for n in 14...35 {
            let ending = String(repeating:"哈",count:n)+"。"
            let split = try Plan.rows(ending,limit:32,tokenizer:verified)
            precondition(split.flatMap{$0.pieces!} == verified.tokenize(Script.normalize(ending)) && split.allSatisfy{$0.size<=32})
        }
        print("PASS · 边界句末标点不独立成段")
        let approx = try Plan.rows(text,limit:32,tokenizer:nil)
        precondition(approx.allSatisfy{$0.pieces == nil})
        print("PASS · 12000 词表、三组 SentencePiece ID、混合标点分段")
    }
}
