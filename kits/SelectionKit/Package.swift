// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SelectionKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SelectionKit", targets: ["SelectionKit"]),
        .library(name: "SelectionKitSystem", targets: ["SelectionKitSystem"]),
    ],
    targets: [
        // Pure logic: hold detection, the selection model, the source protocols, the
        // coordinator (strategy, deadline, privacy rules) and the pure mappings of
        // Apple Event / Accessibility error codes. Foundation and os only.
        .target(name: "SelectionKit"),
        // Real readers: Finder selection through an Apple Event, focused-element selected
        // text through Accessibility, permission probes, the NSWorkspace frontmost app.
        // Compiled only. Nothing in this target has ever been executed.
        .target(name: "SelectionKitSystem", dependencies: ["SelectionKit"]),
        // Does NOT link SelectionKitSystem, so no test can reach a real reader.
        .testTarget(name: "SelectionKitTests", dependencies: ["SelectionKit"]),
    ],
    swiftLanguageModes: [.v6]
)
