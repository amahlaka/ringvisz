// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "RingVisz",
    platforms: [.macOS("14.4")],
    targets: [
        .executableTarget(name: "RingVisz", path: "Sources/RingVisz")
    ]
)
