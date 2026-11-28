// swift-tools-version: 6.2
import PackageDescription

// Monocle: a personal low-latency macOS launcher.
//
// Every target is declared here once. Module authors fill in their own folder
// under Sources/<Target> and Tests/<Target>Tests and never need to edit this
// file (see docs/MODULE_GUIDE.md).

/// Feature modules that start as stubs. Each depends on MonocleCore only, apart
/// from the ones listed in `modulesNeedingUI`.
let featureModules = [
    "MonocleFiles", "MonocleLearning", "MonocleActions", "MonocleCalc", "MonocleWebSearch",
    "MonocleSettingsUI", "MonocleAI", "MonocleCurrency", "MonocleClipboard",
]
/// Modules that draw their own windows and reuse MonocleUI's themes and icon cache.
/// (There is no hotkey recorder control in MonocleUI: the settings module builds
/// its own and pauses the live hotkey through `HotkeyStatusSource.suspend()`.)
let modulesNeedingUI: Set<String> = ["MonocleSettingsUI"]

let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

var targets: [Target] = [
    .target(name: "MonocleCore", path: "Sources/MonocleCore", swiftSettings: swift6),
    .target(name: "MonocleUI", dependencies: ["MonocleCore"], path: "Sources/MonocleUI", swiftSettings: swift6),
    .target(name: "MonocleApps", dependencies: ["MonocleCore"], path: "Sources/MonocleApps", swiftSettings: swift6),
    // Doubles and fixtures shared by every test target (FixedClock, RecordingProviderHost,
    // FixtureProvider, TemporaryStorage). Test targets only: the executable does not link it.
    .target(name: "MonocleTestSupport", dependencies: ["MonocleCore"], path: "Sources/MonocleTestSupport", swiftSettings: swift6),
    .testTarget(name: "MonocleCoreTests", dependencies: ["MonocleCore", "MonocleTestSupport"], path: "Tests/MonocleCoreTests", swiftSettings: swift6),
    .testTarget(name: "MonocleUITests", dependencies: ["MonocleUI", "MonocleCore", "MonocleTestSupport"], path: "Tests/MonocleUITests", swiftSettings: swift6),
    .testTarget(name: "MonocleAppsTests", dependencies: ["MonocleApps", "MonocleCore", "MonocleTestSupport"], path: "Tests/MonocleAppsTests", swiftSettings: swift6),
]

for name in featureModules {
    var deps: [Target.Dependency] = ["MonocleCore"]
    if modulesNeedingUI.contains(name) { deps.append("MonocleUI") }
    targets.append(.target(name: name, dependencies: deps, path: "Sources/\(name)", swiftSettings: swift6))
    targets.append(.testTarget(name: "\(name)Tests", dependencies: [.target(name: name), "MonocleTestSupport"] + deps,
                               path: "Tests/\(name)Tests", swiftSettings: swift6))
}

targets.append(.executableTarget(
    name: "Monocle",
    dependencies: ["MonocleCore", "MonocleUI", "MonocleApps"] + featureModules.map { Target.Dependency.target(name: $0) },
    path: "Sources/Monocle", swiftSettings: swift6))

let package = Package(
    name: "Monocle",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Monocle", targets: ["Monocle"])],
    targets: targets
)
