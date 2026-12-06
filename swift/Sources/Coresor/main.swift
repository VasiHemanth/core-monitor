import AppKit
import Foundation

let args = CommandLine.arguments
let executable = URL(fileURLWithPath: args[0]).lastPathComponent
if executable == "coresor" || ["inspect", "--help", "-h"].contains(args.dropFirst().first ?? "") {
    exit(InspectCommand.run(Array(args.dropFirst())))
}
func arg(after flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
}

if args.contains("--selftest") {
    SelfTest.run(seconds: Int(arg(after: "--selftest") ?? "") ?? 3)
    exit(0)
}
if let dir = arg(after: "--snapshot") {
    _ = NSApplication.shared
    MainActor.assumeIsolated { Snapshot2PNG.run(dir: dir, seconds: Int(arg(after: "--seconds") ?? "") ?? 4) }
    exit(0)
}
if let file = arg(after: "--icon") {
    _ = NSApplication.shared
    MainActor.assumeIsolated { Snapshot2PNG.write(AppIcon(), file, scale: 1) }
    exit(0)
}
CoresorApp.main()
