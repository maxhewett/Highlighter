// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HighlighterVoiceFinder",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "highlighter-voices", targets: ["VoiceFinder"])],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/argmax-oss-swift.git", exact: "1.2.0")
    ],
    targets: [
        .executableTarget(name: "VoiceFinder",
            dependencies: [.product(name: "SpeakerKit", package: "argmax-oss-swift")])
    ]
)
