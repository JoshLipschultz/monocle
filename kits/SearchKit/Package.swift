// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SearchKit",
    // macOS 15 for `Synchronization.Mutex` (the target machine runs macOS 27).
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SearchKit", targets: ["SearchKit"])
    ],
    targets: [
        .target(name: "SearchKit"),
        .testTarget(name: "SearchKitTests", dependencies: ["SearchKit"]),
    ],
    swiftLanguageModes: [.v6]
)
