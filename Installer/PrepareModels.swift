import Foundation

// Reuse the Lite downloader, including its partial files, lock and SHA-256 checks.
@main enum PrepareModels {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 3 else { throw Failure("需要项目目录和模型目录") }
            let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
            let folder = URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true)
            let plan = try ModelAsset.read(root)
            try await ModelInstaller.install(plan,at:folder) { progress in
                let pct = progress.total == 0 ? "" : " \(100 * progress.received / progress.total)%"
                print("MODEL\(pct) \(progress.label)")
                fflush(stdout)
            }
        } catch {
            FileHandle.standardError.write(Data(("模型准备失败 · "+error.localizedDescription+"\n").utf8))
            exit(1)
        }
    }
}
