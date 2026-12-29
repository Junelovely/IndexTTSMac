import AVFoundation
import Foundation

@main enum Formats {
    static func main() throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1])
        let app = URL(fileURLWithPath:FileManager.default.currentDirectoryPath)
            .appendingPathComponent("IndexTTSMac.app/Contents/MacOS/IndexTTSMac")
        for (rate,small,large) in [(44100.0,16460.5,7.5),(48000.0,16396.5,13.5)] {
            for ext in ["wav","mp3","m4a"] {
                let source = root.appendingPathComponent("\(Int(rate)).\(ext)")
                let clip = try AudioFiles.inspect(source,reference:true)
                for seconds in [1.0,15.0] {
                    let start = ext == "wav" ? (seconds == 1 ? small : large)/rate : clip.duration-seconds
                    let span = Span(start:start,end:start+seconds)
                    let part = root.appendingPathComponent(UUID().uuidString+".wav")
                    try AudioFiles.write(source,span:span,to:part,reference:true,expected:clip.stamp)
                    let file = try AVAudioFile(forReading:part)
                    precondition(file.length == Int64(rate*seconds))
                    // A deliberately empty model directory makes the child stop
                    // immediately AFTER its real reference validation succeeds.
                    let job = Job(model:root,voice:source,script:"测试",output:root.appendingPathComponent("unused.wav"),
                                  voiceSpan:span,voiceStamp:clip.stamp)
                    let request = root.appendingPathComponent("job.json")
                    try JSONEncoder().encode(job).write(to:request)
                    let p = Process(), pipe = Pipe()
                    p.executableURL = app
                    p.arguments = ["--job",request.path]
                    p.standardOutput = pipe
                    try p.run()
                    p.waitUntilExit()
                    let status = String(decoding:pipe.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
                    guard p.terminationStatus == 1 && status.contains(Stage.verifying) && status.contains(Stage.failed) else {
                        throw Failure("参考未通过引擎校验")
                    }
                    print("PASS ·",ext,Int(rate),ext == "wav" ? "半帧" : "贴尾",Int(seconds),"秒",file.length,"帧，实际引擎通过音频校验")
                }
            }
        }
    }
}
