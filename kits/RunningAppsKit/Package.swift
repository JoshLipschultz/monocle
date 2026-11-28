// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RunningAppsKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RunningAppsKit", targets: ["RunningAppsKit"]),
        .library(name: "RunningAppsKitAppKit", targets: ["RunningAppsKitAppKit"]),
    ],
    targets: [
        // Pure model: values, protocols, MRU order, snapshot, actions. Foundation only.
        .target(name: "RunningAppsKit"),
        // Real NSWorkspace-backed source and NSRunningApplication-backed control.
        // Tests only ever READ through this target; the control is never run on a live app.
        .target(name: "RunningAppsKitAppKit", dependencies: ["RunningAppsKit"]),
        .testTarget(name: "RunningAppsKitTests", dependencies: ["RunningAppsKit"]),
        .testTarget(name: "RunningAppsKitAppKitTests", dependencies: ["RunningAppsKitAppKit"]),
    ],
    swiftLanguageModes: [.v6]
)
