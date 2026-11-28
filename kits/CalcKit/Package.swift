// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CalcKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "CalcKit", targets: ["CalcKit"])
    ],
    targets: [
        .target(name: "CalcKit"),
        .testTarget(name: "CalcKitTests", dependencies: ["CalcKit"]),
    ],
    swiftLanguageModes: [.v6]
)
