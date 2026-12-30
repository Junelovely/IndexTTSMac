"""Apply the app's additions to a private build copy of the pinned engine.

Each edit specifies a zero-based, end-exclusive range in the original file.
No upstream source or removed lines are stored here. Check each input before
editing and verify the result to catch dependency or line-ending drift.
"""
import hashlib
from pathlib import Path


def adapt(name, original, result, edits):
    path = Path("Sources/IndexTTS2Kit") / name
    data = path.read_bytes()
    if hashlib.sha256(data).hexdigest() != original:
        raise SystemExit(f"Unexpected engine revision in {name}")
    lines = data.decode("utf-8").splitlines(keepends=True)
    for start, end, replacement in reversed(edits):
        lines[start:end] = replacement.splitlines(keepends=True)
    updated = "".join(lines).encode("utf-8")
    if hashlib.sha256(updated).hexdigest() != result:
        raise SystemExit(f"Integration mismatch in {name}")
    path.write_bytes(updated)

adapt("CFM.swift",
      "d9baa7881203543a7afc549c8ac29b1d84e42abd016d1f5c61907781a6f8354b",
      "6541da0729adf4d998256ab9d105785826fe752955b12285249a6acd5bf5c8ae", [
    (65, 65, r"""            if step == 1 || step % 5 == 0 {
                FileHandle.standardOutput.write(Data("扩散 \(step) / \(tSpan.count - 1)\n".utf8))
            }
"""),
])

adapt("GPTV2.swift",
      "3a921f3d3608ed35be4ec6e999d36fda593cab6f95a69eb83ded63ce82815558",
      "2f3e0deaa929d3c387e3eec495f68834aa4f8eadbc659854493156ad821bc0f9", [
    (152, 152, r"""            if i == 0 && verbose {
                FileHandle.standardError.write(Data("GPT hidden \(hidden.dtype)\n".utf8))
            }
"""),
])

adapt("Loading.swift",
      "9b2bafce60c0768ababa464f8972d6969bef27547e270f073ea45fd2f2da1b08",
      "5a17a10c1d1645a9a9e2c75c5a906c47c3f559bc632686fe6c7929522c7c295a", [
    (35, 35, r"""    for (key, value) in module.parameters().flattened() {
        if let tensor = weights[key], tensor.shape != value.shape || tensor.dtype != .float32 {
            throw IndexTTS2Error.badConfig("\(label) \(key) \(tensor.shape) vs \(value.shape) \(tensor.dtype)")
        }
    }
"""),
    (58, 58, r"""    if !unexpectedMissing.isEmpty || !unused.isEmpty {
        throw IndexTTS2Error.badConfig("\(label) 权重键名不匹配")
    }
"""),
])

adapt("Pipeline.swift",
      "a70632b5419266b86d22aa1cd2df88f5cecf45768d6d53051b6b7ec69b620899",
      "4bfdc28b56986e602fb021a014c824959c9ab65d2420e05ad49ac2be261a2569", [
    (56, 56, r"""    public var inputPieces: [String]?
"""),
    (139, 140, r"""        speaker: SpeakerConditioning, emotionEmb: MLXArray? = nil,
        emotionScale: Float = 1, manual: MLXArray? = nil
"""),
    (145, 146, r"""        var emoVec = gpt.getEmovec(emoNCL)
        if let manual {
            emoVec = emoVec * emotionScale + manual
        } else if emotionEmb != nil && emotionScale != 1 {
            let base = gpt.getEmovec(spkNCL)
            emoVec = base + (emoVec - base) * emotionScale
        }
"""),
    (171, 173, r"""        let tokens = options.inputPieces ?? tokenizer.tokenize(text)
        if options.inputPieces != nil && tokens.count > options.maxTextTokensPerSegment { return [] }
        let segments = options.inputPieces != nil ? [tokens] : tokenizer.splitSegments(
"""),
    (196, 196, r"""            if melCodes.count == options.maxMelTokens { return [] }
"""),
    (198, 199, r"""            guard melCodes.count >= 3, melCodes.count < options.maxMelTokens,
                  melCodes.allSatisfy({ (0..<8192).contains($0) }) else { return [] }
"""),
    (203, 203, r"""            // Reject the entire outer attempt if any tokenizer subsegment failed.
            guard segAudio.allSatisfy({ $0.isFinite }),
                  segAudio.contains(where: { abs($0) > 0.001 }) else { return [] }
"""),
    (269, 269, r"""            if options.verbose {
                log("condition \(conditioning.dtype), CFM input \(catCondition.dtype), mel \(melOut.dtype), BigVGAN \(audioOut.dtype)")
            }
            guard catCondition.dtype == .float32, melOut.dtype == .float32, audioOut.dtype == .float32 else { return [] }
"""),
])

adapt("Sampling.swift",
      "6f92314692e45eb90f98ca457c45d47a28a4028de4fb44774c7d1fde3729dfc8",
      "3bd27b946cca296f1eaacd6fc51ebb45218f66c4db5968b6a19b27beaf32ee43", [
    (5, 8, r"""/// then nucleus filtering and categorical sampling.
"""),
    (38, 38, r"""    // Start is a prompt-only token. Never feed it to the 8192-entry codebook.
    logits[vocab-2] = MLXArray(-Float.infinity)
"""),
    (42, 43, r"""        var cutoff = threshold
        if topP > 0 && topP < 1 {
            let candidates = ascending[(vocab-topK)...]
            // Keep the crossing token. Sum from the low end, discarding <= 1-p.
            let tail = cumsum(softmax(candidates), axis: 0)
            let kept = MLX.which(tail .> (1-topP), candidates, MLXArray(Float.infinity))
            cutoff = kept.min()
        }
        logits = MLX.which(logits .>= cutoff, logits, MLXArray(-Float.infinity))
"""),
])

adapt("TextTokenizer.swift",
      "91b590f853cc89f5a2aeed520597686269904c64e7a2a3cf7be984a0fdfb27b2",
      "12c69882fdf332efbe3b60923bc004cc3b03971b0facf11cc3ca8737cdc012f5", [
    (54, 55, r"""            if !hasComma && !hasHyphen && (current.contains(",") || current.contains("\u{2581},")) {
"""),
])

adapt("Profiling.swift",
      "c987a7cb05143684daafc63f7aede5f5678471db2f868299165810f51e8a2921",
      "78666fb860ce33ebdb9addb5e3a954d6a8044c3e3b4c758065ac9d518ac043da", [
    (70, 70, r"""
extension StageTimer {
    public func measuredSeconds() -> [String:Double] {
        lock.lock()
        defer { lock.unlock() }
        return totals
    }
}
"""),
])
