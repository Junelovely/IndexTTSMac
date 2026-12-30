import Foundation
import SwiftUI
import IndexTTS2Kit

let arguments = CommandLine.arguments
if arguments.dropFirst().first == "--mcp" {
    guard arguments.count == 2 else { exit(64) }
    MainActor.assumeIsolated { MCPServer.serve() }
} else if arguments.dropFirst().first == "--job" {
    if arguments.count == 5, arguments[3] == "--watch-parent", let parent = Int32(arguments[4]), parent > 1 {
        guard getppid() == parent else { exit(70) }
        DispatchQueue.global(qos:.userInitiated).async {
            while getppid() == parent { usleep(100_000) }
            _exit(70)
        }
    } else if arguments.count != 3 { exit(64) }
    guard let lease = LocalLock() else { Engine.status("@busy"); exit(75) }
    defer { withExtendedLifetime(lease) {} }
    do {
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
        if arguments.count == 5 { Engine.status("@received") }
        try Engine.run(job)
    } catch {
        let message: String
        if let safe = error as? Failure { message = safe.message }
        else if error is IndexTTS2Error {
            Engine.status(Stage.failed)
            message = "模型参数不兼容，请重新准备模型"
        }
        else { message = "无法处理任务，请检查应用资源、文件权限和可用空间（错误码 \((error as NSError).code)）" }
        Engine.status("失败 · " + message)
        exit(1)
    }
} else {
    StudioApp.main()
}
