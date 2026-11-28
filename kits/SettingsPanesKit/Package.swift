// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SettingsPanesKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SettingsPanesKit", targets: ["SettingsPanesKit"])
    ],
    targets: [
        .target(name: "SettingsPanesKit"),
        .testTarget(name: "SettingsPanesKitTests", dependencies: ["SettingsPanesKit"]),
    ],
    swiftLanguageModes: [.v6]
)
