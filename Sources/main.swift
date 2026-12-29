import Foundation
import SwiftUI
import IndexTTS2Kit

if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--job" {
    do {
        let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2])))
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
