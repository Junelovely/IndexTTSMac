import AVFoundation
import Accelerate
import Foundation

enum Drawer: String, Identifiable { case mcp = "本地 MCP", series = "试听台", voices = "音色库", examples = "示例与预设", history = "生成历史", logs = "运行记录", preview = "分段预览", editor = "专注写稿"; var id: String { rawValue } }
enum Lane: Int, CaseIterable, Sendable { case voice, emotion, result, comparison }
struct Clip: Sendable {
    let url: URL
    let stamp: Stamp
    let duration: Double
    let peaks: [Float]
    let isReference: Bool
    var selection: Span
    var viewport: Span
    var cursor: Double
    var entire: Span { Span(start:0,end:duration) }
    var minSpan: Double { isReference ? 1 : min(0.04,duration) }
    var maxSpan: Double { isReference ? 15 : duration }
    var current: Bool { stamp.matches(url) }
    mutating func move(_ value: Double, left: Bool) {
        if left {
            selection.start = max(viewport.start,min(value,selection.end-minSpan))
            selection.start = max(selection.start,selection.end-maxSpan)
        } else {
            selection.end = min(viewport.end,max(value,selection.start+minSpan))
            selection.end = min(selection.end,selection.start+maxSpan)
        }
        cursor = selection.start
    }
    mutating func place(_ time: Double) {
        let len = selection.duration
        let start = min(max(viewport.start,time),viewport.end-len)
        selection = Span(start:start,end:min(start+len,viewport.end))
        cursor = start
    }
    mutating func crop() { viewport = selection; cursor = selection.start }
    mutating func reset() {
        viewport = entire
        selection = Span(start:0,end:min(duration,maxSpan))
        cursor = 0
    }
}

enum AudioFiles {
    static func open(_ url: URL) throws -> AVAudioFile {
        _ = try Stamp(url)
        let f = try AVAudioFile(forReading:url)
        let rate = f.processingFormat.sampleRate
        guard (8000...192000).contains(rate), (1...2).contains(f.processingFormat.channelCount),
              f.length > 0, Double(f.length)/rate <= 3601 else {
            throw Failure("请使用一小时以内的单声道或立体声音频，采样率 8–192 kHz")
        }
        return f
    }

    static func inspect(_ url: URL, reference: Bool, selection: Span? = nil) throws -> Clip {
        let stamp = try Stamp(url)
        let f = try open(url)
        let duration = Double(f.length)/f.processingFormat.sampleRate
        let range = selection ?? Span(start:0,end:reference ? min(15,duration) : duration)
        if reference && !range.referenceOK {
            throw Failure("参考选区需在音频范围内，时长 1–15 秒")
        }
        _ = try range.frames(rate:f.processingFormat.sampleRate,length:f.length,reference:reference)
        let step = max(1,Int(ceil(Double(f.length)/min(64000,max(2048,duration*60)))))
        var values = [Float](repeating:0,count:(Int(f.length)+step-1)/step)
        guard let buffer = AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:32768) else { throw Failure("无法解析波形") }
        var index = 0
        while index < f.length {
            try Task.checkCancellation()
            try f.read(into:buffer)
            guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { break }
            var offset = 0
            while offset < buffer.frameLength && index < f.length {
                let n = min(step-index%step,Int(buffer.frameLength)-offset)
                for c in 0..<Int(buffer.format.channelCount) {
                    var peak: Float = 0
                    vDSP_maxmgv(channels[c]+offset,1,&peak,vDSP_Length(n))
                    if peak.isFinite { values[index/step] = max(values[index/step],min(1,peak)) }
                }
                offset += n
                index += n
            }
        }
        guard index == f.length, stamp.matches(url) else { throw Failure("音频内容已变更，请重新选择") }
        return Clip(url:url,stamp:stamp,duration:duration,peaks:values,isReference:reference,
                    selection:range,viewport:Span(start:0,end:duration),cursor:range.start)
    }

    // Write only to a new staging path. AVAudioFile finalizes the WAV before publish.
    static func write(_ source: URL, span: Span, to dest: URL, reference: Bool = false, expected: Stamp? = nil, reserved: Int32? = nil) throws {
        let stamp = try expected ?? Stamp(source)
        guard stamp.matches(source) else { throw Failure("参考文件已变更，请重新指定") }
        let input = try open(source)
        let rate = input.processingFormat.sampleRate
        func ownsReservation() -> Bool {
            guard let reserved else { return false }
            var opened = stat(), current = stat()
            return fstat(reserved,&opened)==0 && lstat(dest.path,&current)==0 &&
                opened.st_ino==current.st_ino && opened.st_dev==current.st_dev &&
                current.st_nlink==1 && current.st_mode & S_IFMT == S_IFREG
        }
        guard stamp.matches(source), reserved != nil ? ownsReservation() : !FileManager.default.fileExists(atPath:dest.path),
              source.standardizedFileURL != dest.standardizedFileURL else { throw Failure("音频选区或目标文件无效") }
        let frames = try span.frames(rate:rate,length:input.length,reference:reference)
        var remaining = Int64(frames.count)
        guard remaining > 0, remaining*Int64(input.processingFormat.channelCount)*2 < Int64(UInt32.max)-4096,
              let buffer = AVAudioPCMBuffer(pcmFormat:input.processingFormat,frameCapacity:32768) else { throw Failure("选区过长或过短") }
        let settings: [String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM, AVSampleRateKey:rate,
            AVNumberOfChannelsKey:Int(input.processingFormat.channelCount), AVLinearPCMBitDepthKey:16,
            AVLinearPCMIsFloatKey:false, AVLinearPCMIsBigEndianKey:false, AVLinearPCMIsNonInterleaved:false]
        let file = try AVAudioFile(forWriting:dest,settings:settings)
        if reserved != nil && !ownsReservation() { throw Failure("参考暂存文件已变更") }
        input.framePosition = frames.lowerBound
        while remaining > 0 {
            try Task.checkCancellation()
            try input.read(into:buffer,frameCount:AVAudioFrameCount(min(remaining,32768)))
            guard buffer.frameLength > 0 else { throw Failure("未能完整读取选区") }
            try file.write(from:buffer)
            remaining -= Int64(buffer.frameLength)
        }
        guard stamp.matches(source) else { throw Failure("读取时文件已变更，请重新指定") }
    }

    private static func publish(_ temp: URL, to url: URL) throws {
        guard renamex_np(temp.path,url.path,UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw Failure("同名文件已存在，未覆盖。请换用新文件名。") }
            throw Failure("无法写入 WAV，请检查目录权限和可用空间。")
        }
    }

    static func copyWAV(_ source: URL, to url: URL) throws {
        guard source.pathExtension.lowercased() == "wav", (try Stamp(source)).size > 44,
              try source.resourceValues(forKeys:[.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw Failure("音频失效，请检查文件")
        }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at:temp) }
        try FileManager.default.copyItem(at:source,to:temp)
        try publish(temp,to:url)
    }

    static func export(_ clip: Clip, range: Span, to url: URL) throws {
        guard clip.current, url.resolvingSymlinksInPath() != clip.url.resolvingSymlinksInPath() else { throw Failure("请另选文件名，原件不会被覆盖") }
        if !clip.isReference && range == clip.entire { return try copyWAV(clip.url,to:url) }
        let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at:temp) }
        try write(clip.url,span:range,to:temp,expected:clip.stamp)
        // Do not replace external originals, including files added while exporting.
        try publish(temp,to:url)
    }
}
