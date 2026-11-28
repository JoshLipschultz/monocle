// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LearningKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "LearningKit", targets: ["LearningKit"]),
    ],
    targets: [
        .target(name: "LearningKit"),
        .testTarget(name: "LearningKitTests", dependencies: ["LearningKit"]),
    ],
    swiftLanguageModes: [.v6]
)
