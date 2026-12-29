import AppKit
let target = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("IndexTTSMac.app")
let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
let c = NSWorkspace.OpenConfiguration()
c.createsNewApplicationInstance = true
c.activates = false
c.arguments = ["-ApplePersistenceIgnoreState","YES","-keepHistory","NO"]
c.environment = ["CFFIXED_USER_HOME":scratch.path,"HOME":scratch.path]
let running: NSRunningApplication = try await withCheckedThrowingContinuation { continuation in NSWorkspace.shared.openApplication(at:target,configuration:c) { app,error in if let app { continuation.resume(returning:app) } else { continuation.resume(throwing:error!) } } }
try await Task.sleep(for:.seconds(6))
guard running.isFinishedLaunching, !running.isTerminated, running.bundleURL?.path == target.path else { exit(1) }
print("PASS · NSWorkspace 通过 LaunchServices 启动目标应用，6 秒后已完整启动且仍在运行。")
guard running.terminate() else { exit(2) }
for _ in 0..<80 { if running.isTerminated { break }; try await Task.sleep(for:.milliseconds(100)) }
guard running.isTerminated else { exit(3) }
print("PASS · 仅结束这次启动的测试实例。")
try FileManager.default.removeItem(at:scratch)
