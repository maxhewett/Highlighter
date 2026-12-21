// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "HighlighterCoachingNarrator",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "highlighter-narrator", targets: ["CoachingNarrator"])],
    dependencies: [
        .package(url: "https://github.com/Jud/kokoro-coreml.git", exact: "0.11.2")
    ],
    targets: [
        .executableTarget(name: "CoachingNarrator",
            dependencies: [.product(name: "KokoroCoreML", package: "kokoro-coreml")])
    ]
)
