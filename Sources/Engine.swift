import Foundation
import AVFoundation
import Metal
import MLX
import IndexTTS2Kit

enum Engine {
    static func status(_ message: String) {
        FileHandle.standardOutput.write(Data((message+"\n").utf8))
    }

    static func verify(_ dir: URL, meter: JobMeter) throws {
        let resources = try meter.audit("metal") {
            guard MTLCreateSystemDefaultDevice() != nil else { throw Failure("未检测到 Metal 设备") }
            guard let folder = Bundle.main.resourceURL,
                  FileManager.default.fileExists(atPath:folder.appendingPathComponent("mlx-swift_Cmlx.bundle/Contents/Resources/default.metallib").path)
            else { throw Failure("应用缺少 MLX Metal 资源，请重新构建") }
            return folder
        }
        let hashes = try meter.audit("manifest") { try ModelAudit.manifest(resources) }
        let items = try meter.audit("inspect") { try ModelAudit.inspect(dir,hashes:hashes) }
        let lanes = ModelAudit.lanes(items)
        let samples = try ModelAudit.scan(items,lanes:lanes,profile:meter.enabled) { status($0) }
        try meter.audit("config") {
            let config = try IndexTTS2Config.load(from:dir.appendingPathComponent("config.json"))
            guard config.version == 2, config.quantize_bits == nil, config.sampleRate == 22050,
                  config.gpt.model_dim == 1280, config.gpt.layers == 24 else { throw Failure("模型版本、精度或结构不匹配") }
        }
        // Catch replacement of an early file while a later file was being hashed.
        for item in items { try item.check() }
        meter.record(lanes:lanes,samples:samples)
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
        let meter = JobMeter(enabled:job.profile == true)
        defer { meter.report() }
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
        meter.lap("prepare")
        status(Stage.verifying)
        do { try meter.measure("verify") { try verify(job.model,meter:meter) } }
        catch { status(Stage.failed); throw error }
        guard let voice = job.voice, let output = job.output else {
            status(Stage.verified)
            status("模型校验通过")
            return
        }
        MLX.Memory.cacheLimit = 768*1024*1024
        status("加载 IndexTTS 2.0 · FP32")
        meter.restart()
        let model = try IndexTTSv2(modelDir: job.model, verbose: false, computeDType: .float32, gptDType: .float32)
        let params = job.options
        var encoder: ReferenceEncoder? = try ReferenceEncoder(dir: job.model, verbose: false)
        meter.lap("load")
        status(Stage.verified)
        let parts = job.series?.dialogue != nil ? [] : try Plan.rows(job.script,limit:params.maxTextTokensPerSegment,tokenizer:model.tokenizer)
        meter.lap("tokens")
        if job.series?.variants == true && parts.count != 1 { throw Failure("多情绪试听限一个分段，请精简短稿或调整词元上限") }
        status("提取参考音色")
        let speaker = try model.makeSpeaker(audioURL: voice, using: encoder!, verbose: false)
        if meter.enabled { eval(speaker.style,speaker.spkCondEmb,speaker.promptCondition,speaker.refMel) }
        meter.lap("speaker")
        guard let dir else { throw Failure("未指定输出") }
        // A single ordinary result uses only the original final-file path.
        if job.series?.inline == true && parts.count == 1 { job.series = nil }
        let shelf = try job.series?.shelf(for:output)
        if let redo = job.series?.replacement {
            guard parts.indices.contains(redo.index), parts[redo.index] == redo.segment else {
                throw Failure("分段与原任务不符，请重新生成全稿")
            }
        } else if let series = job.series, !series.independent, let shelf {
            guard parts.count <= 12000 else { throw Failure("分段过多，请分篇生成") }
            let file = dir.appendingPathComponent("plan.json")
            try JSONEncoder().encode(parts).write(to:file,options:.withoutOverwriting)
            guard renamex_np(file.path,shelf.appendingPathComponent("plan.json").path,UInt32(RENAME_EXCL)) == 0 else {
                throw Failure("分段清单写入失败")
            }
            status("@plan \(series.id) \(parts.count) plan.json")
        }
        let request = job.series
        var published = [WavePart]()
        struct ItemFailure: Error {}
        var sharedEmotion: MLXArray?
        func render(_ job: Job, variant: Int? = nil, row: Segment? = nil) throws {
            meter.restart()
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
                if sharedEmotion == nil {
                    guard let encoder else { throw Failure("情绪提取不可用") }
                    status("提取参考情绪")
                    sharedEmotion = try encoder.encodeEmotion(audioURL: url)
                    if meter.enabled, let sharedEmotion { eval(sharedEmotion) }
                }
                reference = sharedEmotion
                scale = job.strength
            }
            meter.lap("emotion")
            let conditioning = model.prepareConditioning(speaker: speaker, emotionEmb: reference,
                                                         emotionScale: scale, manual: manual)
            guard conditioning.dtype == .float32, conditioning.shape == [1,34,1280] else { throw Failure("声学条件精度或形状异常") }
            meter.lap("condition")
            // The speaker and any independent emotion have now been encoded.
            encoder = nil
            var options = GenerationOptions()
            options.profile = meter.enabled
            options.temperature = params.temperature
            options.topK = params.topK
            options.topP = params.topP
            options.repetitionPenalty = params.repetitionPenalty
            options.maxTextTokensPerSegment = params.maxTextTokensPerSegment
            options.diffusionSteps = 25
            options.maxMelTokens = 1050
            options.intervalSilenceMs = 0 // Synthesis.join inserts the only gap.
            options.segmentOverlapMs = 0
            options.verbose = false
            let redo = job.series?.replacement
            let sequence = row.map { [$0] } ?? redo.map { [$0.segment] } ?? parts
            let event = variant == nil ? job.series : request
            do {
                _ = try Synthesis.join(parts:sequence, gapFrames:job.gap*model.sampleRate/1000,
                                       seed:redo?.seed ?? job.seed, progress:status,begin:{ offset in
                    if let event, variant == nil { status("@begin \(event.id) \(variant ?? redo?.index ?? offset)") }
                }, consume:{ index,usedSeed,audio in
                    let i = variant ?? redo?.index ?? index
                    let dest = (shelf ?? dir).appendingPathComponent("\(i).wav")
                    try publish(audio,to:dest)
                    if let event {
                        meter.available()
                        status("@ready \(event.id) \(i) \(i).wav \(usedSeed)")
                    }
                    if variant == nil { published.append(WavePart(file:dest,stamp:try Stamp(dest))) }
                }) { part, seed in
                    options.seed = seed
                    options.inputPieces = part.pieces
                    status("词元 \(part.size) · 上限 \(options.maxTextTokensPerSegment)")
                    status("采样 T=\(options.temperature) K=\(options.topK) P=\(options.topP) R=\(options.repetitionPenalty) gap=\(job.gap) steps=\(options.diffusionSteps) mel=\(options.maxMelTokens)")
                    defer { MLX.Memory.clearCache() }
                    return model.generate(text: part.text, speaker: speaker, options: options, conditioning: conditioning)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if request?.dialogue != nil { throw ItemFailure() }
                throw error
            }
        }
        func publish(_ samples: [Float], to target: URL) throws {
            try meter.measure("write") {
                let wav = dir.appendingPathComponent(UUID().uuidString+".wav")
                try AudioIO.writeWAV(samples,sampleRate:model.sampleRate,to:wav)
                guard renamex_np(wav.path,target.path,UInt32(RENAME_EXCL)) == 0 else {
                    throw Failure("无法保存成品，请检查目录和文件名")
                }
            }
        }
        if let series = job.series, let lines = series.dialogue {
            var successes = 0
            for i in lines.indices {
                status("@begin \(series.id) \(i)")
                let item = job.independentItem(i)
                let rows: [Segment]
                do {
                    rows = try meter.measure("tokens") {
                        try Plan.rows(item.script,limit:params.maxTextTokensPerSegment,tokenizer:model.tokenizer)
                    }
                } catch is Failure {
                    status("@skip \(series.id) \(i) text")
                    continue
                }
                guard rows.count == 1 else {
                    status("@skip \(series.id) \(i) tokens")
                    continue
                }
                do {
                    try render(item,variant:i,row:rows[0])
                    successes += 1
                } catch is ItemFailure {
                    status("@skip \(series.id) \(i) audio")
                }
            }
            guard successes > 0 else { throw Failure("没有成功的台词，请检查各条提示") }
            status("批量完成 · \(successes) / \(lines.count) 条可用")
            return
        }
        if let series = job.series, series.variants {
            var successes = 0
            for i in series.moods.indices {
                status("@begin \(series.id) \(i)")
                do {
                    try render(job.variant(i),variant:i)
                    successes += 1
                } catch {
                    status("@skip \(series.id) \(i)")
                }
            }
            guard successes > 0 else { throw Failure("没有可用版本，请检查磁盘或调整短稿") }
            status("试听完成 · \(successes) / \(series.moods.count) 个版本可用")
            return
        }
        try render(job)
        if job.series?.replacement != nil { status("目标段已生成"); return }
        let frames = try meter.measure("write") {
            try WaveJoin.assemble(published,gap:job.gap,output:output)
        }
        meter.available()
        status(String(format: "生成完成 · %.2f 秒 · MLX 峰值 %.2f GB", Double(frames)/22050, Double(MLX.Memory.peakMemory)/1e9))
    }
}
