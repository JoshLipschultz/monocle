// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EmojiKit",
    platforms: [.macOS(.v15)],
    products: [
        // The runtime library the launcher links. Pure logic, no system reads.
        .library(name: "EmojiKit", targets: ["EmojiKit"]),
        // Build-time only: rebuilds the bundled table from this Mac's resources.
        .executable(name: "emojikit-generate", targets: ["emojikit-generate"]),
    ],
    targets: [
        .target(name: "EmojiKit"),
        .target(name: "EmojiTableBuilder", dependencies: ["EmojiKit"]),
        .executableTarget(name: "emojikit-generate", dependencies: ["EmojiTableBuilder"]),
        .testTarget(name: "EmojiKitTests", dependencies: ["EmojiKit", "EmojiTableBuilder"]),
    ],
    swiftLanguageModes: [.v6]
)
