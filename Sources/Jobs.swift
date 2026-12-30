import Foundation

struct Parameters: Codable, Equatable, Sendable {
    var temperature: Float = 0.8
    var topK = 30
    var topP: Float = 0.8
    var repetitionPenalty: Float = 10
    var maxTextTokensPerSegment = 120
    var valid: Bool {
        (0.1...1.5).contains(temperature) && (2...100).contains(topK) &&
        (0.1...1).contains(topP) && (1...20).contains(repetitionPenalty) &&
        (32...180).contains(maxTextTokensPerSegment)
    }
}

// A new stat call for every comparison. NSURL resource values can be cached
// within one event loop. Old records only have size and a Foundation Date.
struct Stamp: Codable, Equatable, Sendable {
    struct Identity: Codable, Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int
    }
    let size: Int
    let modified: Date
    let identity: Identity?

    init(_ url: URL) throws {
        guard url.isFileURL, ["","localhost"].contains(url.host ?? "") else { throw Failure("请使用本地文件") }
        var info = stat()
        guard stat(url.path,&info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw Failure("找不到音频") }
        size = Int(info.st_size)
        let m = info.st_mtimespec, c = info.st_ctimespec
        modified = Date(timeIntervalSince1970:Double(m.tv_sec) + Double(m.tv_nsec)/1e9)
        identity = Identity(device:info.st_dev,inode:info.st_ino,modifiedSeconds:m.tv_sec,modifiedNanos:m.tv_nsec,
                            changedSeconds:c.tv_sec,changedNanos:c.tv_nsec)
    }

    func matches(_ current: Stamp) -> Bool {
        guard current.size == size else { return false }
        if let identity { return current.identity == identity }
        // Old NSURL and stat dates may differ by one floating-point tick.
        return abs(current.modified.timeIntervalSince(modified)) < 0.000001
    }

    func matches(_ url: URL) -> Bool {
        guard let current = try? Stamp(url) else { return false }
        return matches(current)
    }
}

struct Span: Codable, Equatable, Sendable {
    var start: Double
    var end: Double
    var duration: Double { end-start }
    var valid: Bool { start.isFinite && end.isFinite && start >= 0 && duration > 0 }
    // Allow only representation noise from subtracting two time positions.
    private var tolerance: Double { max(max(start.ulp,end.ulp),Double(15).ulp)*2 }
    var referenceOK: Bool { valid && duration >= 1-tolerance && duration <= 15+tolerance }

    func fits(_ sourceDuration: Double) -> Bool { valid && end <= sourceDuration+tolerance }

    static func referenceFrames(rate: Double) -> ClosedRange<Int64> {
        Int64(rate.rounded(.up))...Int64((rate*15).rounded(.down))
    }

    func frames(rate: Double, length: Int64, reference: Bool) throws -> Range<Int64> {
        guard rate.isFinite, rate >= 8000, rate <= 192000, length > 0, valid,
              fits(Double(length)/rate), !reference || referenceOK,
              end <= 3602 else { throw Failure("音频选区或时长无效") }
        // Round the duration once. At the source tail shift the starting frame
        // back if necessary rather than shortening the requested duration.
        var count = Int64((duration*rate).rounded())
        if reference {
            let legal = Self.referenceFrames(rate:rate)
            count = min(legal.upperBound,max(legal.lowerBound,count))
        }
        guard count > 0, count <= length else { throw Failure("选区超出音频范围") }
        let first = min(Int64((start*rate).rounded()),length-count)
        return first..<(first+count)
    }
}

struct Segment: Codable, Equatable, Sendable {
    let text: String
    let pieces: [String]?
    var line = 1
    var size: Int { pieces?.count ?? text.count }
}

struct Replacement: Codable, Sendable {
    let index: Int
    let segment: Segment
    let seed: UInt64
}

struct Job: Codable {
    var model: URL
    var voice: URL?
    var reference: URL?
    var strength: Float = 1
    var levels: [Float]?
    var script = ""
    var gap = 220
    var seed: UInt64?
    var output: URL?

    var parameters: Parameters?
    var voiceSpan: Span?
    var emotionSpan: Span?
    var randomEmotion: Bool?
    var emotionRows: [Int]?
    var voiceStamp: Stamp?
    var emotionStamp: Stamp?
    var profile: Bool?
    var series: SeriesRequest?
    var segmentSeeds: [UInt64]?
    var options: Parameters { parameters ?? Parameters() }

    func validate() throws {
        if voice == nil && output == nil && script.isEmpty { return } // explicit model check
        if let issue = Script.issue(script) { throw Failure(issue) }
        guard voice != nil, output != nil else { throw Failure("请指定音频和输出文件") }
        if let series {
            if let texts = series.dialogue {
                guard series.moods.isEmpty, series.replacement == nil, series.inline != true,
                      !series.random, script == texts.first,
                      SeriesRequest.dialogueIssue(texts) == nil else { throw Failure("批量台词格式错误，请检查条数和长度") }
            }
            if series.inline == true && (series.variants || series.replacement != nil) { throw Failure("试听任务冲突") }
            if let redo = series.replacement {
                guard !series.variants, (0..<12000).contains(redo.index), redo.segment.pieces != nil,
                      voiceStamp != nil, reference == nil || emotionStamp != nil else { throw Failure("重做快照不完整") }
            }
            guard seed != nil, series.moods.count <= 4,
                  Set(series.moods).count == series.moods.count,
                  !series.variants || (series.moods.count >= 2 && script.count <= SeriesRequest.shortLimit && reference == nil)
            else { throw Failure("请选 2–4 种情绪，并使用不超过 120 字的单段短稿") }
        }
        guard options.valid, voiceSpan?.referenceOK != false, emotionSpan?.referenceOK != false,
              reference != nil || (emotionSpan == nil && emotionStamp == nil),
              voiceStamp == nil || voiceSpan != nil, emotionStamp == nil || emotionSpan != nil, reference == nil || levels == nil,
              randomEmotion == true || emotionRows == nil,
              emotionRows.map(Mix.validRows) ?? true,
              randomEmotion != true || (levels != nil && seed != nil && emotionRows == Mix.rows(seed:seed!)),
              (0...1000).contains(gap), (0...1).contains(strength),
              levels.map({ $0.count == 8 && $0.allSatisfy { (0...1).contains($0) } }) ?? true else {
            throw Failure("选段、采样或情绪参数无效")
        }
    }
}

enum ModelState: String {
    case pending = "待校验", ready = "生成时完整校验", checking = "校验中", valid = "模型已校验", invalid = "校验失败"
}

enum Stage {
    static let verifying = "@model.begin"
    static let verified = "@model.ok"
    static let failed = "@model.failed"
}

enum Synthesis {
    static func join<T>(parts: [T], gapFrames: Int, seed: UInt64?,
                     cancelled: () -> Bool = { Task.isCancelled },
                     progress: (String) -> Void,
                     begin: (Int) -> Void = { _ in },
                     consume: ((Int,UInt64,[Float]) throws -> Void)? = nil,
                     generate: (T,UInt64) throws -> [Float]) throws -> [Float] {
        let base = seed ?? UInt64.random(in: .min ... .max)
        var samples = [Float]()
        var frames = 0
        for (index, part) in parts.enumerated() {
            begin(index)
            let prefix = "第 \(index+1) / \(parts.count) 段 · "
            for attempt in 0...2 {
                if cancelled() { throw CancellationError() }
                progress(prefix + (attempt == 0 ? "生成语音编码" : "重新采样 \(attempt) / 2"))
                if cancelled() { throw CancellationError() }
                // A distinct sequence for retries, without changing first attempts.
                let next = base &+ UInt64(index) &+ UInt64(parts.count * attempt)
                let audio = try generate(part,next)
                if cancelled() { throw CancellationError() }
                guard audio.allSatisfy({ $0.isFinite }), audio.contains(where: { abs($0) > 0.001 }) else {
                    if attempt == 2 { throw Failure("第 \(index+1) 段重试两次后仍无有效语音或超长，请分行或改写。") }
                    continue
                }
                frames += audio.count + (index > 0 ? gapFrames : 0)
                if frames > 22050*3600 { throw Failure("音频超过一小时，请分批生成") }
                if let consume { try consume(index,next,audio) }
                else {
                    if index > 0 { samples.append(contentsOf:repeatElement(0,count:gapFrames)) }
                    samples += audio
                }
                break
            }
        }
        return samples
    }
}

enum Mood: String, Codable, CaseIterable, Sendable {
    case natural, warm, calm, bright
    var name: String {
        switch self {
        case .natural: return "随音色"
        case .warm: return "亲切"
        case .calm: return "沉静"
        case .bright: return "活力"
        }
    }
    var levels: [Float]? {
        switch self {
        case .natural: return nil
        case .warm: return [0.3,0,0,0,0,0,0,0.35]
        case .calm: return [0,0,0,0,0,0.12,0,0.55]
        case .bright: return [0.55,0,0,0,0,0,0.25,0]
        }
    }
}

struct SeriesRequest: Codable, Sendable {
    static let shortLimit = 120
    var id = UUID()
    var moods: [Mood]
    var random = false
    var replacement: Replacement?
    var dialogue: [String]?
    var inline: Bool?
    var variants: Bool { !moods.isEmpty }
    var independent: Bool { variants || dialogue != nil }
    static func dialogueIssue(_ texts: [String]) -> String? {
        guard (2...16).contains(texts.count) else { return "请输入 2–16 条台词，每行一条" }
        for (index,text) in texts.enumerated() {
            if text.contains(where: \.isNewline) || text.count > shortLimit || Script.issue(text) != nil {
                return "第 \(index+1) 条需为可朗读的单行短句，最多 120 字"
            }
        }
        return nil
    }
    func shelf(for output: URL) throws -> URL {
        let root = output.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(id.uuidString)
        var st = stat()
        guard lstat(root.path,&st) == 0, st.st_uid == getuid(), st.st_mode & S_IFMT == S_IFDIR,
              st.st_mode & 0o077 == 0, root.path != output.deletingLastPathComponent().path
        else { throw Failure("试听目录不可用") }
        return root
    }
}

extension Job {
    func independentItem(_ index: Int) -> Job {
        guard let lines = series?.dialogue else { return variant(index) }
        var item = self
        item.series = nil
        item.seed = (seed ?? 0) &+ UInt64(index)
        item.script = lines[index]
        if randomEmotion == true, let s = item.seed { item.emotionRows = Mix.rows(seed:s) }
        return item
    }
    func variant(_ index: Int) -> Job {
        guard let series, series.moods.indices.contains(index), let seed else { return self }
        var copy = self
        copy.series = nil
        copy.reference = nil
        copy.emotionSpan = nil
        copy.emotionStamp = nil
        copy.strength = 1
        copy.levels = series.moods[index].levels
        let choice = seed &+ UInt64(index)
        copy.seed = choice
        let random = series.random && copy.levels != nil
        copy.randomEmotion = random
        copy.emotionRows = random ? Mix.rows(seed:choice) : nil
        return copy
    }
}
