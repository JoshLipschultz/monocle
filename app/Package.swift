// swift-tools-version: 6.2
import PackageDescription

// Monocle: a personal low-latency macOS launcher.
//
// Every target is declared here once. Module authors fill in their own folder
// under Sources/<Target> and Tests/<Target>Tests and never need to edit this
// file (see docs/MODULE_GUIDE.md).

/// Feature modules that start as stubs. Each depends on MonocleCore, plus the
/// kit products listed for it in `kitProducts` (and MonocleUI for the ones in
/// `modulesNeedingUI`).
let featureModules = [
    "MonocleFiles", "MonocleLearning", "MonocleActions", "MonocleCalc", "MonocleWebSearch",
    "MonocleSettingsUI", "MonocleAI", "MonocleCurrency", "MonocleClipboard",
    "MonocleSystemCommands", "MonocleSettingsPanes", "MonocleRunningApps", "MonocleEmoji",
    "MonocleSelection", "MonocleProjects", "MonocleShortcuts",
]

/// The finished logic packages in ../kits that the app links, by package name.
/// A package is listed here only once it builds on its own (`swift build` in
/// its folder).
let kitPackages = [
    "CalcKit", "CurrencyKit", "ActionsKit", "HandoffKit", "SearchKit", "LearningKit",
    "FileIndexKit", "ClipboardKit", "SystemCommandsKit", "SettingsPanesKit", "RunningAppsKit", "EmojiKit",
    "SelectionKit", "TextKit",
]

/// Which kit products each module links: (product, package). The first product
/// of a kit is its pure logic (Foundation only). A second one, where the kit
/// has it, holds the real AppKit or system implementations: the module's
/// adapter constructs those in `register(in:)`; tests use the kit's protocols
/// with fakes and never run them.
let kitProducts: [String: [(product: String, package: String)]] = [
    "MonocleCalc": [("CalcKit", "CalcKit")],
    "MonocleCurrency": [("CurrencyKit", "CurrencyKit")],
    "MonocleActions": [("ActionsKit", "ActionsKit"), ("ActionsKitAppKit", "ActionsKit")],
    "MonocleAI": [("HandoffKit", "HandoffKit")],
    "MonocleWebSearch": [("SearchKit", "SearchKit")],
    "MonocleLearning": [("LearningKit", "LearningKit")],
    "MonocleFiles": [("FileIndexKit", "FileIndexKit")],
    "MonocleClipboard": [("ClipboardKit", "ClipboardKit"), ("ClipboardKitAppKit", "ClipboardKit")],
    "MonocleSystemCommands": [("SystemCommandsKit", "SystemCommandsKit"), ("SystemCommandsKitSystem", "SystemCommandsKit")],
    "MonocleSettingsPanes": [("SettingsPanesKit", "SettingsPanesKit")],
    "MonocleRunningApps": [("RunningAppsKit", "RunningAppsKit"), ("RunningAppsKitAppKit", "RunningAppsKit")],
    "MonocleEmoji": [("EmojiKit", "EmojiKit")],
    // Instant Send (SPEC 20): hold detection and the selection readers, plus HandoffKit for
    // "Send to Claude" on several files and "Ask Claude" on selected text, and TextKit for held text's transforms.
    "MonocleSelection": [("SelectionKit", "SelectionKit"), ("SelectionKitSystem", "SelectionKit"), ("HandoffKit", "HandoffKit"),
                         ("TextKit", "TextKit")],
    // Developer projects: "Start Claude Code Session" goes through HandoffKit's route.
    "MonocleProjects": [("HandoffKit", "HandoffKit")],
]
/// Modules that draw their own windows and reuse MonocleUI's themes and icon cache.
/// (There is no hotkey recorder control in MonocleUI: the settings module builds
/// its own and pauses the live hotkey through `HotkeyStatusSource.suspend()`.)
/// MonocleSelection needs `LauncherSubject`, the shared contract of the Instant Send panel state.
let modulesNeedingUI: Set<String> = ["MonocleSettingsUI", "MonocleSelection"]

let swift6: [SwiftSetting] = [.swiftLanguageMode(.v6)]

/// Extra dependencies of a module's test target: the Settings UI's Search Engines renders draw
/// the shipped engines' tiles, so their fixture is built from SearchKit's table.
let extraTestDependencies: [String: [Target.Dependency]] = [
    "MonocleSettingsUI": [.target(name: "MonocleWebSearch"), .product(name: "SearchKit", package: "SearchKit")],
]

var targets: [Target] = [
    .target(name: "MonocleCore", path: "Sources/MonocleCore", swiftSettings: swift6),
    .target(name: "MonocleUI", dependencies: ["MonocleCore"], path: "Sources/MonocleUI", swiftSettings: swift6),
    .target(name: "MonocleApps", dependencies: ["MonocleCore"], path: "Sources/MonocleApps", swiftSettings: swift6),
    // Doubles and fixtures shared by every test target (FixedClock, RecordingProviderHost,
    // FixtureProvider, TemporaryStorage). Test targets only: the executable does not link it.
    .target(name: "MonocleTestSupport", dependencies: ["MonocleCore"], path: "Sources/MonocleTestSupport", swiftSettings: swift6),
    .testTarget(name: "MonocleCoreTests", dependencies: ["MonocleCore", "MonocleTestSupport"], path: "Tests/MonocleCoreTests", swiftSettings: swift6),
    // MonocleWebSearch and SearchKit only so the search-engine renders draw the shipped engines' tiles.
    .testTarget(name: "MonocleUITests", dependencies: ["MonocleUI", "MonocleCore", "MonocleTestSupport", "MonocleWebSearch",
                                                       .product(name: "SearchKit", package: "SearchKit")],
                path: "Tests/MonocleUITests", swiftSettings: swift6),
    .testTarget(name: "MonocleAppsTests", dependencies: ["MonocleApps", "MonocleCore", "MonocleTestSupport"], path: "Tests/MonocleAppsTests", swiftSettings: swift6),
]

for name in featureModules {
    var deps: [Target.Dependency] = ["MonocleCore"]
    if modulesNeedingUI.contains(name) { deps.append("MonocleUI") }
    for kit in kitProducts[name] ?? [] { deps.append(.product(name: kit.product, package: kit.package)) }
    targets.append(.target(name: name, dependencies: deps, path: "Sources/\(name)", swiftSettings: swift6))
    targets.append(.testTarget(name: "\(name)Tests", dependencies: [.target(name: name), "MonocleTestSupport"] + deps
                                   + (extraTestDependencies[name] ?? []),
                               path: "Tests/\(name)Tests", swiftSettings: swift6))
}

targets.append(.executableTarget(
    name: "Monocle",
    dependencies: ["MonocleCore", "MonocleUI", "MonocleApps"] + featureModules.map { Target.Dependency.target(name: $0) },
    path: "Sources/Monocle", swiftSettings: swift6))

// Every module registered together, over fakes: ordering between providers, keyword routing,
// action ids, the cost of one keystroke with everything present, and pictures of mixed results.
// It links every app module, MonocleUI (for off-screen rendering) and the kits' pure-logic
// products (for the kits' protocols, which the fakes implement). See docs/ARCHITECTURE.md section 11.
var integrationDeps: [Target.Dependency] = ["MonocleCore", "MonocleUI", "MonocleApps", "MonocleTestSupport"]
var integrationKits: Set<String> = []
for name in featureModules {
    integrationDeps.append(.target(name: name))
    // The first product of a kit is its pure logic: the protocols the fakes implement (once each).
    if let kit = kitProducts[name]?.first, integrationKits.insert(kit.product).inserted {
        integrationDeps.append(.product(name: kit.product, package: kit.package))
    }
}
targets.append(.testTarget(name: "MonocleIntegrationTests", dependencies: integrationDeps,
                           path: "Tests/MonocleIntegrationTests", swiftSettings: swift6))

let package = Package(
    name: "Monocle",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Monocle", targets: ["Monocle"])],
    dependencies: kitPackages.map { .package(path: "../kits/\($0)") },
    targets: targets
)
