// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TextKit",
    platforms: [.macOS(.v15)],
    products: [
        // Pure text transforms for text held by Instant Send (Foundation and CryptoKit only).
        .library(name: "TextKit", targets: ["TextKit"]),
    ],
    targets: [
        .target(name: "TextKit"),
        .testTarget(name: "TextKitTests", dependencies: ["TextKit"]),
    ],
    swiftLanguageModes: [.v6]
)
