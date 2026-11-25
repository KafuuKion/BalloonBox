// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BalloonBox",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "BalloonBox", targets: ["BalloonBox"])],
    targets: [
        .executableTarget(name: "BalloonBox", resources: [.process("Resources")])
    ]
)
