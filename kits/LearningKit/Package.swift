// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LearningKit",
    // macOS 15 for `Synchronization.Mutex` (the target machine runs macOS 27).
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LearningKit", targets: ["LearningKit"])
    ],
    targets: [
        .target(name: "LearningKit"),
        .testTarget(name: "LearningKitTests", dependencies: ["LearningKit"]),
    ],
    swiftLanguageModes: [.v6]
)
