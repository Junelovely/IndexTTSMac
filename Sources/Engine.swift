import Foundation
import CryptoKit
import AVFoundation
import Metal
import MLX
import IndexTTS2Kit

enum Engine {
    static func status(_ message: String) {
        FileHandle.standardOutput.write(Data((message+"\n").utf8))
    }

    static func verify(_ dir: URL) throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw Failure("未检测到 Metal 设备") }
        guard let resources = Bundle.main.resourceURL,
              FileManager.default.fileExists(atPath: resources.appendingPathComponent("mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib").path)
        else { throw Failure("应用缺少 MLX Metal 资源，请重新构建") }
        for file in ["main", "converted"] {
            let manifest = try String(contentsOf: resources.appendingPathComponent(file+".sha256"), encoding: .utf8)
            let lines = manifest.split(separator: "\n")
            guard lines.count == (file == "main" ? 6 : 5) else { throw Failure("内置校验清单损坏") }
            for line in lines {
                let fields = line.split(separator: " ")
                guard fields.count == 2 else { throw Failure("内置校验清单损坏") }
                let name = String(fields[1])
                status("校验 " + name)
                guard let handle = try? FileHandle(forReadingFrom: dir.appendingPathComponent(name)) else {
                    throw Failure("无法读取 \(name)。请选择完整模型目录或使用「下载或导入模型」。")
                }
                defer { try? handle.close() }
                var hash = SHA256()
                while let chunk = try handle.read(upToCount: 4*1024*1024), !chunk.isEmpty {
                    hash.update(data: chunk)
                }
                guard hash.finalize().map({ String(format:"%02x",$0) }).joined() == fields[0] else {
                    throw Failure("\(name) 校验失败。仅支持指定的 IndexTTS 2.0 FP32 模型，请移走损坏文件并重新准备。")
                }
            }
        }
        let config = try IndexTTS2Config.load(from: dir.appendingPathComponent("config.json"))
        guard config.version == 2, config.quantize_bits == nil, config.sampleRate == 22050,
              config.gpt.model_dim == 1280, config.gpt.layers == 24 else { throw Failure("模型版本、精度或结构不匹配") }
    }

    static func validateAudio(_ url: URL) throws {
        guard let f = try? AVAudioFile(forReading: url) else { throw Failure("读不到参考音频，请改用 WAV 或 M4A 文件") }
        let format = f.processingFormat
        let expected = f.length
        guard (1...2).contains(format.channelCount), (8000...192000).contains(format.sampleRate),
              Span.referenceFrames(rate:format.sampleRate).contains(expected) else {
            throw Failure("请使用 1–15 秒的单声道或立体声参考音频，采样率 8–192 kHz")
        }
        guard let b = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:32768) else {
            throw Failure("参考音频解码失败")
        }
        // AVAudioFile may return a short, non-final read even for local WAVs.
        // Require every declared frame and propagate a premature EOF.
        var decoded: AVAudioFramePosition = 0
        var energy = 0.0
        while decoded < expected {
            try f.read(into:b,frameCount:AVAudioFrameCount(min(expected-decoded,32768)))
            guard let channels = b.floatChannelData, b.frameLength > 0 else { throw Failure("参考音频读取不完整") }
            for i in 0..<Int(b.frameLength) {
                let sample = Double(channels[0][i] + channels[Int(format.channelCount)-1][i])/2
                energy += sample*sample
            }
            decoded += AVAudioFramePosition(b.frameLength)
        }
        guard decoded == expected else { throw Failure("参考音频读取不完整") }
        // The energy covers the whole clip, including any partial final buffer.
        guard energy.isFinite, energy > 1e-8*Double(decoded) else { throw Failure("参考音频无有效声音，请换用清晰的人声") }
    }

    static func run(_ job: Job) throws {
        try job.validate()
        var job = job
        let dir = job.output?.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        var staged = false
        defer { if staged, let dir { try? FileManager.default.removeItem(at:dir) } }
        if let dir, let target = job.output {
            guard target.isFileURL, !FileManager.default.fileExists(atPath:target.path) else {
                throw Failure("请指定新的本地 WAV 文件，已有文件不会被覆盖")
            }
            try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            staged = true
            if job.voiceSpan != nil || job.emotionSpan != nil { status("准备参考选区") }
            if let voice = job.voice, let span = job.voiceSpan {
                let wav = dir.appendingPathComponent("speaker.wav")
                try AudioFiles.write(voice,span:span,to:wav,reference:true,expected:job.voiceStamp)
                job.voice = wav
            }
            if let emotion = job.reference, let span = job.emotionSpan {
                let wav = dir.appendingPathComponent("style.wav")
                try AudioFiles.write(emotion,span:span,to:wav,reference:true,expected:job.emotionStamp)
                job.reference = wav
            }
        }
        if let voice = job.voice { try validateAudio(voice) }
        if let reference = job.reference { try validateAudio(reference) }
        status(Stage.verifying)
        do { try verify(job.model) }
        catch { status(Stage.failed); throw error }
        guard let voice = job.voice, let output = job.output else {
            status(Stage.verified)
            status("模型校验通过")
            return
        }
        MLX.Memory.cacheLimit = 768*1024*1024
        status("加载 IndexTTS 2.0 · FP32")
        let model = try IndexTTSv2(modelDir: job.model, verbose: true, computeDType: .float32, gptDType: .float32)
        let params = job.options
        status("提取参考音色")
        let encoder = try ReferenceEncoder(dir: job.model, verbose: true)
        status(Stage.verified)
        let parts = try Plan.rows(job.script,limit:params.maxTextTokensPerSegment,tokenizer:model.tokenizer)
        let speaker = try model.makeSpeaker(audioURL: voice, using: encoder, verbose: true)
        var manual: MLXArray?, reference: MLXArray?, scale: Float = 1
        if let levels = job.levels {
            let bank = try MLX.loadArrays(url: job.model.appendingPathComponent("emotion.safetensors"))
            guard let styles = bank["style"], let emotions = bank["emotion"] else { throw Failure("缺少情绪矩阵") }
            let (vector,residual) = try Mix.blend(levels, voice: speaker.style.asArray(Float.self),
                styles: styles.asArray(Float.self), bank: emotions.asArray(Float.self),
                strength: job.strength, rows: job.randomEmotion == true ? job.emotionRows : nil)
            manual = MLXArray(vector,[1,1280])
            scale = residual
            status("八维情绪融合 · 原声保留 \(Mix.percent(scale))%")
        } else if let url = job.reference {
            status("提取参考情绪")
            reference = try encoder.encodeEmotion(audioURL: url)
            scale = job.strength
        }
        let conditioning = model.prepareConditioning(speaker: speaker, emotionEmb: reference,
                                                     emotionScale: scale, manual: manual)
        guard conditioning.dtype == .float32, conditioning.shape == [1,34,1280] else { throw Failure("声学条件精度或形状异常") }
        var options = GenerationOptions()
        options.temperature = params.temperature
        options.topK = params.topK
        options.topP = params.topP
        options.repetitionPenalty = params.repetitionPenalty
        options.maxTextTokensPerSegment = params.maxTextTokensPerSegment
        options.diffusionSteps = 25
        options.maxMelTokens = 1050
        options.intervalSilenceMs = 0 // Synthesis.join inserts the only gap.
        options.segmentOverlapMs = 0
        options.verbose = true
        let samples = try Synthesis.join(parts: parts, gapFrames: job.gap*model.sampleRate/1000,
                                         seed: job.seed, progress: status) { part, seed in
            options.seed = seed
            options.inputPieces = part.pieces
            status("词元 \(part.size) · 上限 \(options.maxTextTokensPerSegment)")
            status("采样 T=\(options.temperature) K=\(options.topK) P=\(options.topP) R=\(options.repetitionPenalty) gap=\(job.gap) steps=\(options.diffusionSteps) mel=\(options.maxMelTokens)")
            defer { MLX.Memory.clearCache() }
            return model.generate(text: part.text, speaker: speaker, options: options, conditioning: conditioning)
        }
        guard let wav = dir?.appendingPathComponent("result.wav") else { throw Failure("未指定输出") }
        try AudioIO.writeWAV(samples, sampleRate: model.sampleRate, to: wav)
        guard renamex_np(wav.path,output.path,UInt32(RENAME_EXCL)) == 0 else { throw Failure("无法保存成品，请检查目录和文件名") }
        status(String(format: "生成完成 · %.2f 秒 · MLX 峰值 %.2f GB", Double(samples.count)/22050, Double(MLX.Memory.peakMemory)/1e9))
    }
}
