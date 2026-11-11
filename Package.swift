// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MultiSpeakerSync",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MultiSpeakerCore", targets: ["MultiSpeakerCore"]),
        .library(name: "MultiSpeakerUI", targets: ["MultiSpeakerUI"]),
        .executable(name: "MultiSpeakerSyncApp", targets: ["MultiSpeakerSyncApp"]),
        .executable(name: "msync-diag", targets: ["msync-diag"]),
    ],
    targets: [
        .target(name: "RTAtomics"),
        .target(name: "MultiSpeakerCore", dependencies: ["RTAtomics"]),
        .target(name: "MultiSpeakerUI", dependencies: ["MultiSpeakerCore"]),
        .executableTarget(name: "MultiSpeakerSyncApp", dependencies: ["MultiSpeakerUI"]),
        .executableTarget(name: "msync-diag", dependencies: ["MultiSpeakerCore"]),
        .testTarget(name: "MultiSpeakerCoreTests", dependencies: ["MultiSpeakerCore"]),
        .testTarget(name: "MultiSpeakerUITests", dependencies: ["MultiSpeakerUI", "MultiSpeakerCore"]),
    ],
    swiftLanguageModes: [.v5]
)
