// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Coresor",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "Coresor", path: "Sources/Coresor")
    ]
)
