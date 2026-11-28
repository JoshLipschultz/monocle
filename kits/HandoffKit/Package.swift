// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HandoffKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HandoffKit", targets: ["HandoffKit"])
    ],
    targets: [
        .target(name: "HandoffKit"),
        .testTarget(name: "HandoffKitTests", dependencies: ["HandoffKit"]),
    ],
    swiftLanguageModes: [.v6]
)
