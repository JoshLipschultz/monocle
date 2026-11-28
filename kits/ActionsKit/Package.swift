// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ActionsKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ActionsKit", targets: ["ActionsKit"]),
        .library(name: "ActionsKitAppKit", targets: ["ActionsKitAppKit"]),
    ],
    targets: [
        // Pure model + catalogue + runner. Foundation only.
        .target(name: "ActionsKit"),
        // Real executors (NSWorkspace, NSPasteboard, FileManager trash).
        // Compiled, never exercised by tests.
        .target(name: "ActionsKitAppKit", dependencies: ["ActionsKit"]),
        .testTarget(name: "ActionsKitTests", dependencies: ["ActionsKit"]),
    ],
    swiftLanguageModes: [.v6]
)
