// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SystemCommandsKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SystemCommandsKit", targets: ["SystemCommandsKit"]),
        .library(name: "SystemCommandsKitSystem", targets: ["SystemCommandsKitSystem"]),
    ],
    targets: [
        // Catalogue, search, settings, runner, mechanism plans. Foundation only, no side
        // effects except the settings store writing into the directory it is given.
        .target(name: "SystemCommandsKit"),
        // Real mechanisms (osascript, IOKit, Process, CFPreferences, FileManager unmount).
        // The real mechanisms are compiled only, never executed.
        .target(name: "SystemCommandsKitSystem", dependencies: ["SystemCommandsKit"]),
        // Does not link the system target, so nothing here can reach a real mechanism.
        .testTarget(name: "SystemCommandsKitTests", dependencies: ["SystemCommandsKit"]),
        // Links the system target but tests ONLY its safe plumbing: the child-process
        // runner against /usr/bin/true, /usr/bin/false and /usr/bin/tail, and the
        // osascript error parser on canned text. It must never call
        // LiveMechanismExecutor.execute, LiveSystemControl or LiveSystemStateQuery.
        .testTarget(
            name: "SystemCommandsKitSystemTests",
            dependencies: ["SystemCommandsKit", "SystemCommandsKitSystem"]),
    ],
    swiftLanguageModes: [.v6]
)
