// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CurrencyKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CurrencyKit", targets: ["CurrencyKit"])
    ],
    targets: [
        .target(name: "CurrencyKit"),
        .testTarget(name: "CurrencyKitTests", dependencies: ["CurrencyKit"]),
    ],
    swiftLanguageModes: [.v6]
)
