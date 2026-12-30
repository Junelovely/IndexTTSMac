import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

extension Studio {
    func snapshot(_ output: URL) -> Job {
        let seed = UInt64(seedText) ?? UInt64.random(in:0...UInt64.max)
        let random = mode == 2 && randomEmotion
        return Job(model:model,voice:voice,reference:mode == 1 ? reference : nil,
                   strength:mode == 0 ? 1 : strength,levels:mode == 2 ? levels : nil,
                   script:script,gap:gap,seed:seed,output:output,parameters:settings,
                   voiceSpan:clips[.voice]?.selection,emotionSpan:mode == 1 ? clips[.emotion]?.selection : nil,
                   randomEmotion:random,emotionRows:random ? Mix.rows(seed:seed) : nil,
                   voiceStamp:clips[.voice]?.stamp,emotionStamp:mode == 1 ? clips[.emotion]?.stamp : nil, profile:profiling)
    }

    func resetParameters() { settings = Parameters(); seedText = ""; gap = 220 }

    func clear(_ lane: Lane) {
        if playingLane == lane { stop() }
        loads[lane]?.cancel()
        loads[lane] = nil
        loading.remove(lane)
        issues[lane] = nil
        clips[lane] = nil
        if lane == .voice { voice = nil }
        if lane == .emotion { reference = nil }
    }

    func invalidate(_ lane: Lane) {
        clear(lane)
        markIssue(lane,"文件失效或已变更，请重新指定")
    }

    func load(_ url: URL, into lane: Lane, selection: Span? = nil, expected: Stamp? = nil) {
        guard !closing else { return }
        clear(lane)
        loading.insert(lane)
        let ref = lane == .voice || lane == .emotion
        if ref && !busy && (lane == .voice || mode == 1) {
            resetSeriesFeedback()
            failed = false
        }
        let decoder = Task.detached(priority:.userInitiated) {
            try AudioFiles.inspect(url,reference:ref,selection:selection)
        }
        loads[lane] = Task {
            defer { if !Task.isCancelled { loading.remove(lane) } }
            do {
                let clip = try await withTaskCancellationHandler(operation:{try await decoder.value},onCancel:{decoder.cancel()})
                try Task.checkCancellation()
                guard expected?.matches(clip.stamp) != false, clip.current else { invalidate(lane); return }
                clips[lane] = clip
                if lane == .voice { voice = url }
                if lane == .emotion { reference = url }
                if ref && !busy && !variantActivity && (lane == .voice || mode == 1) {
                    if let issue = requiredReferenceIssue { note(issue) }
                    else if voice != nil && (mode != 1 || reference != nil) {
                        failed = false
                        status = "参考已载入"
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                markIssue(lane,(error as? Failure)?.message ?? "无法读取文件，请重新指定")
            }
        }
    }

    func stop() {
        playbackIssue = nil
        gapTask?.cancel()
        gapTask = nil
        following = nil
        playbackID = UUID()
        playTask?.cancel()
        playTask = nil
        player?.stop()
        player = nil
        playingShelf = nil
        playing = nil
        playingLane = nil
    }

    func seek(_ lane: Lane, to time: Double) {
        guard let clip = clips[lane] else { return }
        let position = min(max(time,clip.viewport.start),clip.viewport.end)
        clips[lane]?.cursor = position
        if playingLane == lane {
            if position >= playEnd || position < playStart || player == nil { stop() }
            else { player?.currentTime = position; playingTime = position }
        }
    }

    func play(_ url: URL, muted: Bool = false) {
        if playing == url { stop(); return }
        enqueue(url,lane:nil,range:nil,muted:muted)
    }

    func listen(_ lane: Lane, selected: Bool, muted: Bool = false) {
        guard let clip = clips[lane] else { return }
        if playingLane == lane { stop(); return }
        guard clip.current else { invalidate(lane); return }
        let cursor = clip.cursor < clip.viewport.end-0.02 ? clip.cursor : clip.viewport.start
        let range = selected ? clip.selection : Span(start:cursor,end:clip.viewport.end)
        enqueue(clip.url,lane:lane,range:range,muted:muted)
    }

    func enqueue(_ url: URL, lane: Lane?, range: Span?, muted: Bool, continuing: Int? = nil) {
        guard !closing, recorder.active == nil else { return }
        stop()
        following = continuing
        let id = playbackID
        playingLane = lane
        playing = url
        playStart = range?.start ?? 0
        playEnd = range?.end ?? .infinity
        playingTime = playStart
        playTask = Task {
            do {
                let result = try await Task.detached(priority:.userInitiated) {
                    let audio = try AVAudioPlayer(contentsOf:url)
                    if muted { audio.volume = 0 }
                    guard audio.prepareToPlay() else { throw Failure("播放器无法准备") }
                    return PreparedPlayer(audio)
                }.value
                guard playbackID == id, !Task.isCancelled else { return }
                let audio = result.value
                audio.currentTime = playStart
                player = audio
                guard audio.play() else { throw Failure("无法播放") }
                while playbackID == id && audio.isPlaying {
                    let time = audio.currentTime
                    if time >= playEnd { break }
                    playingTime = time
                    try await Task.sleep(for:.milliseconds(12))
                }
                if playbackID == id {
                    if let continuing, following == continuing { finishSegment(continuing) }
                    else { stop() }
                }
            } catch {
                guard playbackID == id, !Task.isCancelled, !closing else { return }
                stop()
                let reason = continuing == nil ? "播放失败，请检查音频和输出设备" : "接续试听失败，请检查音频和输出设备"
                playbackIssue = reason
                note(reason)
            }
        }
    }

    func export(_ lane: Lane, selected: Bool) {
        guard let clip = clips[lane] else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = selected ? "配音选区.wav" : "配音.wav"
        panel.message = "为保护原件，请使用新的文件名"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await export(clip,selected:selected,to:url) }
    }
    func export(_ clip: Clip, selected: Bool, to url: URL) async {
        guard beginSave("正在导出 WAV…") else { return }
        defer { endSave() }
        do {
            try await Task.detached {
                try AudioFiles.export(clip,range:selected ? clip.selection : clip.viewport,to:url)
            }.value
            failed = false
            status = "已导出 WAV"
        } catch { fail((error as? Failure)?.message ?? "导出失败，请检查目录权限") }
    }

    func pin() {
        guard let a = clips[.result], !busy else { return }
        guard a.current else { invalidate(.result); return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
        guard beginSave("正在保留对照…") else { return }
        Task {
            defer { endSave() }
            do {
                try await Task.detached { try FileManager.default.copyItem(at:a.url,to:url) }.value
                clear(.comparison)
                if let pinned { try? FileManager.default.removeItem(at:pinned) }
                pinned = url
                load(url,into:.comparison,selection:a.selection)
                status = "已保留为 B，可生成新的 A"
            } catch { fail("无法保留对照音频") }
        }
    }

    func record(_ lane: Lane) {
        guard !busy else { return }
        stop()
        recorder.request(lane) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let url):
                privateSources.insert(url)
                load(url,into:lane)
            case .failure(let error): fail(error.message)
            }
        }
    }

    func refresh() async {
        do {
            history = try await vault.list(.history)
            voices = try await vault.list(.voices)
        } catch { libraryError("无法读取资料库，请检查目录权限") }
    }

    func libraryError(_ message: String) {
        libraryNotice = LibraryNotice(message:message,error:true)
        fail(message)
    }

    func exportHistory(_ source: URL, to dest: URL?) async {
        libraryNotice = nil
        guard let dest, beginSave("正在导出 WAV…") else { return }
        libraryNotice = LibraryNotice(message:"正在导出 WAV…",error:false)
        defer { endSave() }
        do {
            try await Task.detached { try AudioFiles.copyWAV(source,to:dest) }.value
            failed = false
            status = "已导出 WAV"
            libraryNotice = LibraryNotice(message:"已导出 WAV",error:false)
        } catch { libraryError((error as? Failure)?.message ?? "音频失效或无法写入") }
    }

    func removeFromLibrary(_ item: Entry?) async {
        guard beginSave("正在移除…") else { return }
        defer { endSave() }
        stop()
        libraryNotice = nil
        do {
            if let item { try await vault.remove(item) }
            else { try await vault.clearHistory() }
            failed = false
            status = item == nil ? "已清空历史" : "已移除记录"
            libraryNotice = LibraryNotice(message:status,error:false)
        } catch { libraryError("未能移除记录，请检查文件是否完整及目录权限") }
        await refresh()
        checkLinks()
    }

    func checkLinks() {
        for lane in Lane.allCases where clips[lane]?.current == false { invalidate(lane) }
    }

    func use(_ sample: Sample) {
        guard !busy else { return }
        stop()
        script = sample.text
        mode = sample.mode
        strength = sample.strength
        levels = sample.levels
        randomEmotion = false
        if let url = sample.voice { load(url,into:.voice) }
        clear(.emotion)
        if let url = sample.emotion { load(url,into:.emotion) }
    }

    func restore(_ entry: Entry) {
        guard let job = entry.job, !busy else { return }
        stop()
        failed = false
        clear(.voice); clear(.emotion)
        script = job.script
        settings = job.options
        gap = job.gap
        seedText = job.seed.map(String.init) ?? ""
        mode = job.levels != nil ? 2 : (job.reference != nil ? 1 : 0)
        strength = job.strength
        levels = job.levels ?? Array(repeating:0,count:8)
        randomEmotion = job.randomEmotion ?? false
        for (url,stamp,range,lane) in [(job.voice,entry.voiceStamp,job.voiceSpan,Lane.voice),
                                       (job.reference,entry.emotionStamp,job.emotionSpan,Lane.emotion)] {
            guard let url else { continue }
            if entry.ownedRecordings.contains(url.lastPathComponent) && url.deletingLastPathComponent().path == vault.directory(entry).path {
                privateSources.insert(url)
            }
            guard let stamp, stamp.matches(url) else { invalidate(lane); continue }
            load(url,into:lane,selection:range,expected:stamp)
        }
    }
}

// AVAudioPlayer is prepared off the main thread, then exclusively owned by Studio.
private struct PreparedPlayer: @unchecked Sendable {
    let value: AVAudioPlayer
    init(_ value: AVAudioPlayer) { self.value = value }
}
