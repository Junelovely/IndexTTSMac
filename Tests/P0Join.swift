import Foundation

@main struct P0Join {
    static func main() throws {
        let args = CommandLine.arguments.dropFirst()
        let parts = try args.dropFirst().map {
            let file = URL(fileURLWithPath:$0)
            return WavePart(file:file,stamp:try Stamp(file))
        }
        _ = try WaveJoin.assemble(parts,gap:220,output:URL(fileURLWithPath:args.first!))
    }
}
