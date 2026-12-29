import AVFoundation
import Foundation

protocol RecordingDevice: AnyObject {
    var isRecording: Bool { get }
    var currentTime: TimeInterval { get }
    var url: URL { get }
    var delegate: AVAudioRecorderDelegate? { get set }
    func record(forDuration duration: TimeInterval) -> Bool
    func stop()
}
extension AVAudioRecorder: RecordingDevice {}

@MainActor final class Recorder: NSObject, AVAudioRecorderDelegate, ObservableObject {
    @Published private(set) var active: Lane?
    @Published private(set) var waiting = false
    @Published private(set) var seconds: Double = 0
    private var device: RecordingDevice?
    private var callback: ((Result<URL,Failure>) -> Void)?
    private var token = UUID()
    private var monitor: Task<Void,Never>?
    private var fallback: Task<Void,Never>?
    private var validating = false
    private let authorize: () async -> Bool
    private let makeDevice: (URL) throws -> RecordingDevice
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    init(authorize: @escaping () async -> Bool = { await AVCaptureDevice.requestAccess(for:.audio) },
         makeDevice: @escaping (URL) throws -> RecordingDevice = { url in
             try AVAudioRecorder(url:url,settings:[AVFormatIDKey:kAudioFormatLinearPCM,
                 AVNumberOfChannelsKey:1,AVSampleRateKey:44100,AVLinearPCMBitDepthKey:16])
         }) {
        self.authorize = authorize
        self.makeDevice = makeDevice
        super.init()
    }

    // The only production caller is the user's microphone button.
    func request(_ lane: Lane, completion: @escaping (Result<URL,Failure>) -> Void) {
        guard active == nil else { return }
        active = lane
        seconds = 0
        waiting = true
        callback = completion
        let id = token
        monitor = Task {
            let allowed = await authorize()
            guard token == id else { return }
            waiting = false
            guard allowed else { finish(.failure(Failure("麦克风未获授权，可选择文件或在系统隐私设置中允许访问"))); return }
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let r = try makeDevice(folder.appendingPathComponent(UUID().uuidString+".wav"))
                r.delegate = self
                device = r
                guard r.record(forDuration:15) else { throw Failure("录音设备不可用") }
                let deadline = ContinuousClock.now + .seconds(16)
                while token == id && !Task.isCancelled && r.isRecording && ContinuousClock.now < deadline {
                    seconds = r.currentTime // display only, never used to decide whether to keep a file
                    try? await Task.sleep(for:.milliseconds(100))
                }
                if token == id && !Task.isCancelled { stop() }
            } catch { finish(.failure(Failure("无法开始录音，请检查输入设备"))) }
        }
    }

    func stop() {
        guard let r = device, fallback == nil, !validating else { return }
        monitor?.cancel()
        let id = token
        // stop closes the file. An interruption may suppress the delegate callback.
        r.stop()
        guard id == token, !validating else { return }
        fallback = Task {
            try? await Task.sleep(for:.milliseconds(500))
            if !Task.isCancelled && token == id { completed(r,success:true) }
        }
    }

    func cancel() {
        let r = device
        callback = nil
        finish(.failure(Failure("已取消录音")))
        if let url = r?.url, url.deletingLastPathComponent().path == folder.path {
            try? FileManager.default.removeItem(at:url)
        }
    }
    func close() {
        cancel()
        try? FileManager.default.removeItem(at:folder)
    }

    private func finish(_ result: Result<URL,Failure>) {
        let done = callback
        token = UUID()
        callback = nil
        monitor?.cancel()
        monitor = nil
        fallback?.cancel()
        fallback = nil
        validating = false
        let r = device
        device = nil
        r?.delegate = nil
        if r?.isRecording == true { r?.stop() }
        active = nil
        waiting = false
        done?(result)
    }

    // Callbacks, manual stop and the no-callback fallback share a single gate.
    // Only the closed, decodable WAV determines length, including the 1 s boundary.
    func completed(_ r: RecordingDevice, success: Bool) {
        guard device === r else { return }
        guard success else { finish(.failure(Failure("录音写入失败，请重试"))); return }
        guard !validating else { return }
        validating = true
        monitor?.cancel()
        fallback?.cancel()
        if r.isRecording { r.stop() }
        let id = token, url = r.url
        fallback = Task {
            try? await Task.sleep(for:.seconds(3))
            if !Task.isCancelled && token == id { finish(.failure(Failure("录音校验超时，请重试"))) }
        }
        Task {
            let valid = await Task.detached {
                guard let file = try? AudioFiles.open(url) else { return false }
                let rate = file.processingFormat.sampleRate
                guard Span.referenceFrames(rate:rate).contains(file.length),
                      let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:32768) else { return false }
                var remaining = file.length
                do {
                    while remaining > 0 {
                        try file.read(into:buffer,frameCount:AVAudioFrameCount(min(remaining,32768)))
                        guard buffer.frameLength > 0 else { return false }
                        remaining -= Int64(buffer.frameLength)
                    }
                } catch { return false }
                return remaining == 0
            }.value
            guard token == id, device === r else { return }
            finish(valid ? .success(url) : .failure(Failure("录音需为 1–15 秒，且能完整读取，请重试")))
        }
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in completed(recorder,success:flag) }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in completed(recorder,success:false) }
    }
}
