import AppKit
import Foundation

let args = CommandLine.arguments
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
if args.contains("--chip3d-snapshot") {
    guard let dir = arg(after: "--chip3d-snapshot"), !dir.hasPrefix("--") else {
        fputs("Usage: --chip3d-snapshot <directory> [--seconds N] [--spreader]\n", stderr)
        exit(2)
    }
    _ = NSApplication.shared
    do {
        try MainActor.assumeIsolated {
            let output = try Chip3DSnapshot.write(to: dir, seconds: Int(arg(after: "--seconds") ?? "") ?? 3,
                                     showSpreader: args.contains("--spreader"))
            print("wrote \(output.path)")
        }
    } catch {
        fputs("3D snapshot failed: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
    exit(0)
}
if let file = arg(after: "--icon") {
    _ = NSApplication.shared
    MainActor.assumeIsolated { Snapshot2PNG.write(AppIcon(), file, scale: 1) }
    exit(0)
}
CoreMonitorApp.main()
