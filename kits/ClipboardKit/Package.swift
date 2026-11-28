// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ClipboardKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ClipboardKit", targets: ["ClipboardKit"]),
        .library(name: "ClipboardKitAppKit", targets: ["ClipboardKitAppKit"]),
    ],
    targets: [
        // Pure logic: Foundation only.
        .target(name: "ClipboardKit"),
        // The only place that imports AppKit: the NSPasteboard-backed adapter.
        .target(name: "ClipboardKitAppKit", dependencies: ["ClipboardKit"]),
        // Tests depend on the pure target only, so they can never reach the real pasteboard.
        .testTarget(name: "ClipboardKitTests", dependencies: ["ClipboardKit"]),
    ],
    swiftLanguageModes: [.v6]
)
