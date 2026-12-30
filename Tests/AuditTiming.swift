import Foundation

@main enum AuditTiming {
    static func main() throws {
        let args = CommandLine.arguments
        let folder = URL(fileURLWithPath:args[1])
        let resources = URL(fileURLWithPath:args[2])
        let start = DispatchTime.now().uptimeNanoseconds
        let items = try ModelAudit.inspect(folder,hashes:ModelAudit.manifest(resources))
        let lanes = ModelAudit.lanes(items)
        print("lanes",lanes)
        let samples = try ModelAudit.scan(items,lanes:lanes,profile:args.contains("on"),progress:{_ in})
        for item in items { try item.check() }
        let end = DispatchTime.now().uptimeNanoseconds
        for s in samples { print(s.tag,"read_us",s.read/1000,"sha_us",s.sha/1000) }
        print("scan_ms",(end-start)/1000000)
    }
}
