// UNVERIFIED: never executed (the kit's rule: no real implementation runs, even in tests).

import AppKit
import SelectionKit

/// The frontmost app from `NSWorkspace.shared.frontmostApplication`.
///
/// Read it on the main actor at the moment the hold is recognised, before the panel is
/// shown: if the panel activates Monocle, the frontmost app is Monocle from then on.
public struct WorkspaceFrontmostAppReader: FrontmostAppProviding {
    public init() {}

    @MainActor public func frontmostApp() -> SourceApp? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return SourceApp(
            bundleID: app.bundleIdentifier,
            name: app.localizedName ?? app.bundleIdentifier ?? "pid \(app.processIdentifier)",
            pid: app.processIdentifier)
    }
}

extension SelectionCoordinator {
    /// The coordinator wired to the real readers.
    public static func system(
        configuration: SelectionConfiguration = SelectionConfiguration(launcherBundleID: Bundle.main.bundleIdentifier),
        promptPolicy: AutomationPromptPolicy = .doNotPrompt
    ) -> SelectionCoordinator {
        SelectionCoordinator(
            finderReader: FinderSelectionReader(promptPolicy: promptPolicy, finderBundleID: configuration.finderBundleID),
            textReader: AccessibilityTextReader(),
            configuration: configuration)
    }
}
