// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BalloonBox",
    defaultLocalization: "zh-Hans",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "BalloonBox", targets: ["BalloonBox"]),
        .library(name: "BalloonAVBD", targets: ["BalloonAVBD"])
    ],
    targets: [
        .target(
            name: "BalloonAVBD",
            path: "Sources/BalloonBox/Dynamics/AVBD"
        ),
        .executableTarget(
            name: "BalloonBox",
            dependencies: ["BalloonAVBD"],
            exclude: ["Dynamics/AVBD"],
            resources: [.process("Resources")]
        ),
        .executableTarget(
            name: "AVBDBench",
            dependencies: ["BalloonAVBD"],
            path: "Experiments/AVBDBench"
        )
    ]
)
