// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "CoreMonitor",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "CoreMonitor", path: "Sources/CoreMonitor")
    ]
)
