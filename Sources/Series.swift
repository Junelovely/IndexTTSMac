import SwiftUI
import Foundation

// A sibling of the worker's scratch directory. Playback and copies retain
// this object independently, including across subsequent jobs and replacement.
final class Shelf: @unchecked Sendable {
    let url: URL
    private let inode: UInt64
    init(work: URL, id: UUID) throws {
        url = work.deletingLastPathComponent().appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        var st = stat()
        guard lstat(url.path,&st) == 0, st.st_mode & S_IFMT == S_IFDIR else { throw Failure("无法建立试听目录") }
        inode = st.st_ino
    }
    var valid: Bool {
        var st = stat()
        return lstat(url.path,&st) == 0 && st.st_ino == inode && st.st_mode & S_IFMT == S_IFDIR && st.st_uid == getuid()
    }
    deinit { if valid { try? FileManager.default.removeItem(at:url) } }
}

struct Take: Sendable {
    let shelf: Shelf
    let url: URL
    let stamp: Stamp
    let seed: UInt64
    init(_ shelf: Shelf, index: Int, seed: UInt64) throws {
        self.shelf = shelf
        self.seed = seed
        url = shelf.url.appendingPathComponent("\(index).wav")
        stamp = try Stamp(url)
        guard shelf.valid, regular(url), try WaveJoin.frames(url) > 0 else { throw Failure("试听文件不完整") }
    }
    var valid: Bool { shelf.valid && regular(url) && stamp.matches(url) }
}

private func regular(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path,&st) == 0 && st.st_mode & S_IFMT == S_IFREG && st.st_nlink == 1 && st.st_uid == getuid()
}

@MainActor final class SeriesRun {
    let source: Job
    let request: SeriesRequest
    let shelf: Shelf
    let persist: Bool
    var takes = [Int:Take]()
    var errors = [Int:String]()
    var current: Int?
    var next = 0
    var ended = false
    var protocolError = false
    var dialogueOutcome: LibraryNotice?
    func title(_ i:Int) -> String {
        if request.dialogue != nil { return "台词 \(i+1) / \(count)" }
        return request.moods[i].name
    }
    var parts = [Segment]()
    var count: Int { request.dialogue?.count ?? (request.variants ? request.moods.count : parts.count) }
    var complete: Bool { ended && count > 0 && takes.count == count }
    var redoIndex: Int?
    init(_ job: Job, work: URL, persist: Bool) throws {
        guard let request = job.series else { throw Failure("缺少试听任务") }
        self.source = job
        self.request = request
        self.persist = persist
        shelf = try Shelf(work:work,id:request.id)
    }
    func receive(_ line: String) {
        let fields = line.split(separator:" ",omittingEmptySubsequences:false)
        guard !ended, !protocolError, line.utf8.count <= 1024, fields.count >= 3, fields[1] == request.id.uuidString else { return }
        let prior = (next,current)
        defer {
            // A line for this batch must advance its state. Foreign or stale IDs
            // were ignored above and cannot stop the active worker.
            if request.dialogue != nil && prior == (next,current) { protocolError = true }
        }
        if fields[0] == "@plan" {
            let file = shelf.url.appendingPathComponent("plan.json")
            guard !request.independent, request.replacement == nil, parts.isEmpty, fields.count == 4,
                  fields[3] == "plan.json", let n = Int(fields[2]), (1...12000).contains(n),
                  shelf.valid, regular(file), let size = try? Stamp(file).size, size <= 8_000_000,
                  let items = try? JSONDecoder().decode([Segment].self,from:Data(contentsOf:file)),
                  items.count == n, items.allSatisfy({ $0.line > 0 && $0.pieces != nil && (1...source.options.maxTextTokensPerSegment).contains($0.size) })
            else { return }
            parts = items
            return
        }
        guard next < count, fields[2] == String(next) else { return }
        if fields[0] == "@begin", fields.count == 3, current == nil {
            current = next
            return
        }
        guard current == next else { return }
        if fields[0] == "@skip", fields.count == 4, request.dialogue != nil {
            switch fields[3] {
            case "tokens": errors[next] = "超出单段词元上限"
            case "text": errors[next] = "无法分词"
            case "audio": errors[next] = "采样或写入失败"
            default: return
            }
        } else if fields[0] == "@skip", fields.count == 3, request.variants {
            errors[next] = "生成失败"
        } else if fields[0] == "@ready", fields.count == 5, fields[3] == "\(next).wav", let seed = UInt64(fields[4]) {
            let first = request.replacement?.seed ?? ((source.seed ?? 0) &+ UInt64(next))
            let stride = request.independent || request.replacement != nil ? 1 : count
            guard (0...2).contains(where:{ seed == first &+ UInt64($0*stride) }) else { return }
            do {
                takes[next] = try Take(shelf,index:next,seed:seed)
            } catch {
                errors[next] = "文件无效"
                if request.dialogue != nil { protocolError = true }
            }
        } else { return }
        current = nil
        next += 1
    }
}

extension Studio {
    func startVariants() {
        let moods = Mood.allCases.filter { chosen.contains($0) }
        guard moods.count >= 2 else { fail("请至少选择两种情绪"); return }
        start(series:SeriesRequest(moods:moods,random:randomVersions))
    }

    func hear(_ take: Take, muted: Bool = false) {
        guard take.valid else { seriesNotice = "试听文件失效"; return }
        play(take.url,muted:muted)
        if playing == take.url { playingShelf = take.shelf }
    }

    func saveTake(_ take: Take,index: Int) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "配音-\(index+1).wav"
        if panel.runModal() == .OK, let url = panel.url { Task { await copyTake(take,to:url) } }
    }

    // This transfer has its own lifetime. It never touches worker busy/cancel.
    func copyTake(_ take: Take,to dest: URL) async {
        guard !closing, transfers == 0 else { return }
        transfers += 1
        defer { endTransfer() }
        do {
            try await Task.detached {
                guard take.valid else { throw Failure("试听文件失效") }
                try AudioFiles.copyWAV(take.url,to:dest)
            }.value
            seriesNotice = "已导出 WAV"
        } catch { seriesNotice = (error as? Failure)?.message ?? "导出失败" }
    }

    func endTransfer() {
        transfers -= 1
        if closing && !busy && transfers == 0 { finishClose() }
    }

    func adopt(_ index: Int) async {
        guard !closing, transfers == 0, let run = seriesRun, run.request.independent,
              let take = run.takes[index], take.valid, !busy || work != nil && !run.ended else { return }
        transfers += 1
        defer { endTransfer() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dest = folder.appendingPathComponent("配音.wav")
        do {
            try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            try await Task.detached { try AudioFiles.copyWAV(take.url,to:dest) }.value
            guard !closing, seriesRun === run else { throw CancellationError() }
            var job = run.source.independentItem(index)
            job.output = dest
            job.segmentSeeds = [take.seed]
            replaceResult(dest)
            seriesNotice = "已选用「"+run.title(index)+"」为 A"
            if run.persist {
                do {
                    _ = try await vault.saveResult(job,privateSources:privateSources)
                    history = try await vault.list(.history)
                } catch { seriesNotice = "已选为 A，历史保存失败，请及时导出" }
            }
        } catch {
            try? FileManager.default.removeItem(at:folder)
            seriesNotice = "选用失败，保留原成品"
        }
    }

    func replaceResult(_ url: URL) {
        clear(.result)
        removeOutput()
        output = url
        currentLane = .result
        load(url,into:.result)
    }
}

extension Studio {
    func redo(_ index: Int) {
        guard !busy, transfers == 0, let run = seriesRun, run.complete, run.parts.indices.contains(index),
              let current = run.takes[index], current.valid else { return }
        let job = run.source
        guard canSubmit, model == job.model, let voice = job.voice, job.voiceStamp?.matches(voice) == true,
              job.reference.map({job.emotionStamp?.matches($0) == true}) ?? true else {
            seriesNotice = "原模型或参考已变更，请恢复原文件或重新生成全稿"
            return
        }
        let target = Replacement(index:index,segment:run.parts[index],seed:current.seed &+ UInt64(run.count*3))
        start(series:SeriesRequest(moods:[],replacement:target),original:run)
    }

    func rejoin(_ run: SeriesRun,index: Int,replacement: Take,folder: URL,result: URL,persist: Bool) {
        let files = (0..<run.count).compactMap { $0 == index ? replacement : run.takes[$0] }
        let gap = run.source.gap
        busy = true
        run.redoIndex = index
        status = "重新拼接第 \(index+1) 段…"
        joining = Task {
            defer {
                run.redoIndex = nil
                joining = nil
                endSave()
            }
            do {
                guard files.count == run.count, files.allSatisfy(\.valid) else { throw Failure("分段不完整") }
                let task = Task.detached(priority:.userInitiated) {
                    try WaveJoin.assemble(files.map { WavePart(file:$0.url,stamp:$0.stamp) },gap:gap,output:result)
                }
                _ = try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
                guard !closing, !cancelled, seriesRun === run, !Task.isCancelled else { throw CancellationError() }
                run.takes[index] = replacement
                replaceResult(result)
                status = "已替换第 \(index+1) 段 · 按原任务拼接"
                if persist {
                    saving = true
                    var job = run.source
                    job.output = result
                    job.series = nil
                    job.segmentSeeds = files.map(\.seed)
                    do {
                        _ = try await vault.saveResult(job,privateSources:privateSources)
                        history = try await vault.list(.history)
                        checkLinks()
                    } catch { fail("新成品未能保存历史，请及时导出") }
                }
            } catch {
                try? FileManager.default.removeItem(at:folder)
                if cancelled { status = "已取消拼接，保留原成品" }
                else { fail("重新拼接失败，保留原段和成品") }
            }
        }
    }
}

extension Studio {
    var dialogueLines: [String] {
        guard dialogueText.utf8.count <= 32768 else { return [] }
        return dialogueText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in:.whitespaces) }.filter { !$0.isEmpty }
    }

    var dialogueFeedback: Feedback {
        if busy { return Feedback(message:status,error:failed,disabled:true) }
        if dialogueText.utf8.count > 32768 {
            return Feedback(message:"台词输入过长，请拆成更小的批次",error:true,disabled:true)
        }
        if let issue = SeriesRequest.dialogueIssue(dialogueLines) ?? inputProblem(variants:false,dialogue:true) {
            return Feedback(message:issue,error:true,disabled:true)
        }
        if transfers > 0 { return Feedback(message:"正在保存…",error:false,disabled:true) }
        if let run = seriesRun, run.request.dialogue == dialogueLines {
            // A fresh attempt may fail before it can replace the previous run.
            if dialogueActivity { return Feedback(message:status,error:failed,disabled:false) }
            if let outcome = run.dialogueOutcome {
                return Feedback(message:outcome.message,error:outcome.error,disabled:false)
            }
        }
        return Feedback(message:"已准备 \(dialogueLines.count) 条，每条独立保存",error:false,disabled:false)
    }

    func startDialogue() {
        guard !dialogueFeedback.disabled else { return }
        start(series:SeriesRequest(moods:[],dialogue:dialogueLines))
    }

    func audition(_ index: Int, continuous: Bool, muted: Bool = false) {
        guard let run = inlineRun, run.parts.indices.contains(index),
              !closing, recorder.active == nil else { return }
        stop()
        listenIndex = index
        followMuted = muted
        if continuous {
            following = index
            advanceIfReady(run)
        } else if let take = run.takes[index], take.valid {
            hear(take,muted:muted)
        } else { inlineNotice = "此段尚不可用" }
    }

    func advanceIfReady(_ run: SeriesRun) {
        guard inlineRun === run, let i = following, playing == nil, gapTask == nil, !closing else { return }
        guard let take = run.takes[i] else {
            if run.ended { stop(); inlineNotice = "后续分段不可用" }
            return
        }
        guard take.valid, recorder.active == nil else { stop(); inlineNotice = "无法继续试听"; return }
        listenIndex = i
        enqueue(take.url,lane:nil,range:nil,muted:followMuted,continuing:i)
        playingShelf = take.shelf
    }

    var continuationMessage: String? {
        guard let run = inlineRun, let next = following, playing == nil else { return nil }
        if gapTask != nil { return "段间停顿 · \(run.source.gap) ms" }
        guard !run.ended, run.takes[next] == nil else { return nil }
        return "缓冲中 · 等待第 \(next+1) 段，可随时停止"
    }

    func finishSegment(_ index: Int) {
        guard let run = inlineRun, index+1 < run.count else { stop(); return }
        stop()
        let id = playbackID
        following = index+1
        let delay = run.source.gap
        gapTask = Task { [weak self,weak run] in
            try? await Task.sleep(for:.milliseconds(delay))
            guard let self, let run, !Task.isCancelled, playbackID == id, inlineRun === run else { return }
            gapTask = nil
            advanceIfReady(run)
        }
    }
}
