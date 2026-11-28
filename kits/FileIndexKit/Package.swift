// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FileIndexKit",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "FileIndexKit", targets: ["FileIndexKit"])
    ],
    targets: [
        .target(name: "FileIndexKit"),
        .testTarget(name: "FileIndexKitTests", dependencies: ["FileIndexKit"]),
    ],
    swiftLanguageModes: [.v6]
)
