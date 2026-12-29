import Foundation
import Darwin

// Both directories live under the same project root. Atomically swap a verified
// previous build or publish exclusively. On failure the previous build stays put.
let args = CommandLine.arguments
guard args.count == 4 else { exit(2) }
let flags = args[3] == "replace" ? RENAME_SWAP : RENAME_EXCL
guard renamex_np(args[1], args[2], UInt32(flags)) == 0 else {
    perror("无法安装应用")
    exit(1)
}
