import Foundation

@main enum MCPSafety {
    static func main() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let expected = ProcessInfo.processInfo.environment["INDEXTTS_ISOLATED_HOME"],
              home.resolvingSymlinksInPath().path==URL(fileURLWithPath:expected).resolvingSymlinksInPath().path,
              FileManager.default.fileExists(atPath:home.appendingPathComponent(".mcp-test").path) else { exit(90) }
        let exe = home.appendingPathComponent("工作台 \"测试\".app/Contents/MacOS/IndexTTSMac")
        let config = try MCPPolicy.configuration(exe)
        let parsed = try JSONSerialization.jsonObject(with:Data(config.utf8)) as! [String:[String:[String:Any]]]
        let command = parsed["mcpServers"]!["indextts"]!
        precondition(command["command"] as? String==exe.path && command["args"] as? [String]==["--mcp"])
        print("PASS MCP configuration round trip with spaces, Unicode and quotes")
        try LocalLock.directory(LocalLock.root)
        try LocalLock.directory(LocalLock.runtime)
        let base = try MCPPolicy().destination()
        let id = UUID()
        let output = try MCPOutput(base,id:id,managed:true)
        let sample = home.appendingPathComponent("fixture.wav")
        try (WaveJoin.header(22050)+Data(repeating:1,count:44100)).write(to:sample)
        var item = MCPItem(index:1,seed:"99")
        try output.publish(sample,item:&item)
        let manifest = MCPManifest(job_id:id,items:[item])
        try output.save(manifest)
        let metadata = output.url.appendingPathComponent("manifest.json")
        let keep = Data("unrelated".utf8)
        try keep.write(to:metadata,options:.atomic)
        do { try output.save(manifest); fatalError("modified manifest overwritten") } catch {}
        let foreign = output.url.appendingPathComponent("02.wav")
        try keep.write(to:foreign)
        MCPOutput.rotate(limit:1)
        guard try Data(contentsOf:metadata)==keep, try Data(contentsOf:foreign)==keep,
              !FileManager.default.fileExists(atPath:output.url.appendingPathComponent("01.wav").path) else { exit(91) }
        print("PASS quota only deletes owned unchanged files, modified manifest and unrelated WAV kept")
        let project = home.appendingPathComponent("project")
        try LocalLock.directory(project)
        let grant = try DirectoryGrant(project)
        try FileManager.default.moveItem(at:project,to:home.appendingPathComponent("former"))
        try LocalLock.directory(project)
        do { _ = try MCPOutput(grant,id:UUID(),managed:false); fatalError("replaced project accepted") } catch {}
        print("PASS same-path project directory replacement rejected")
        let clip = try AudioFiles.inspect(sample,reference:true)
        try MCPPolicy.grantTemporary([clip],lifetime:0.15)
        let temp = try MCPPolicy.read().voices.first!
        precondition(temp.valid)
        Thread.sleep(forTimeInterval:0.25)
        MCPPolicy.expire()
        precondition(!FileManager.default.fileExists(atPath:temp.audio.path))
        print("PASS expired private audio removed")
    }
}
