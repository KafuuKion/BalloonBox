// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BalloonBoxLinuxProjectInspector",
    products: [
        .executable(name: "balloonbox-project", targets: ["balloonbox-project"]),
        .executable(name: "balloonbox-stage", targets: ["balloonbox-stage"]),
    ],
    targets: [
        .systemLibrary(name: "zlib", pkgConfig: "zlib", providers: [.apt(["zlib1g-dev"])]),
        .target(name: "BBLinuxCrypto", linkerSettings: [.linkedLibrary("crypto")]),
        .target(name: "BBProjectArchive", dependencies: ["zlib", "BBLinuxCrypto"]),
        .executableTarget(name: "balloonbox-project", dependencies: ["BBProjectArchive"]),
        .executableTarget(name: "balloonbox-stage", dependencies: ["BBProjectArchive", "zlib"]),
        .testTarget(name: "BBProjectArchiveTests", dependencies: ["BBProjectArchive"]),
    ]
)
