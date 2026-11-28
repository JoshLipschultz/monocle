import Foundation
import MonocleCore
import RunningAppsKit
import RunningAppsKitAppKit

/// Running apps: the keywords "running", "quit" and "switch" list them most recently used
/// first (Switch To, Hide, Quit, Force Quit), and the commands "Quit All Other Apps" and
/// "Hide Others" act on every app but the one in use. Also publishes `RunningAppsService`,
/// the cheap "is this installed app running" answer for a running indicator.
///
/// The NSWorkspace-backed source and control (`RunningAppsKitAppKit`) are constructed here and
/// nowhere else, inside the factory the provider calls from `start(host:)`; `register` itself
/// reads nothing. Tests call `register(in:launcherBundleID:scheduleResync:makeModel:)` with fakes.
///
/// This file is the module's entry point: the app's composition root already lists
/// `RunningAppsModule` and calls `register(in:)` at launch (see docs/MODULE_GUIDE.md).
public enum RunningAppsModule: MonocleModule {
    public static let moduleName = "RunningApps"
    public static let isImplemented = true

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, launcherBundleID: Bundle.main.bundleIdentifier,
                 scheduleResync: { work in DispatchQueue.global(qos: .userInitiated).async(execute: work) },
                 makeModel: { configuration in
                     RunningAppsModel(source: WorkspaceRunningAppsSource(), control: WorkspaceAppControl(),
                                      configuration: configuration)
                 })
    }

    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar, launcherBundleID: String?,
                         scheduleResync: @escaping RunningAppsProvider.ResyncScheduler,
                         makeModel: @escaping RunningAppsProvider.ModelFactory) -> RunningAppsProvider {
        let store = registrar.settings
        @MainActor func options() -> RunningAppsOptions {
            store.settings.moduleSettings(moduleName, as: RunningAppsOptions.self) ?? RunningAppsOptions()
        }
        @MainActor func change(_ edit: (inout RunningAppsOptions) -> Void) {
            var o = options()
            edit(&o)
            store.update { $0.setModuleSettings(moduleName, o) }
        }

        let provider = RunningAppsProvider(options: { options() }, launcherBundleID: launcherBundleID,
                                           scheduleResync: scheduleResync, makeModel: makeModel)
        registrar.add(provider: provider)
        registrar.setKindRank(0, for: RunningAppsProvider.appKind)          // a running app is an app
        registrar.setKindRank(3, for: RunningAppsProvider.commandKind)      // with the other commands
        registrar.add(actions: RunningAppsActions(provider: provider),
                      for: [RunningAppsProvider.appKind, RunningAppsProvider.commandKind])
        registrar.provide(RunningAppsService.self, provider)
        // The token is not kept: the observation lasts as long as the store, like the provider.
        store.observe { [weak provider] _, _ in provider?.optionsDidChange() }

        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Running Apps", symbol: "square.stack.3d.up") {
            [SettingsField(id: "enabled", label: "Show running apps and their commands",
                           help: "Type “running”, “quit” or “switch” and a space to list the apps that are open.",
                           kind: .toggle,
                           get: { .bool(options().enabled) }, set: { v in change { $0.enabled = v.boolValue ?? true } }),
             SettingsField(id: "includeMenuBarApps", label: "Include menu bar apps",
                           help: "Also list apps that have no Dock icon.",
                           kind: .toggle,
                           get: { .bool(options().includeMenuBarApps) },
                           set: { v in change { $0.includeMenuBarApps = v.boolValue ?? false } }),
             SettingsField(id: "keepRunning", label: "Keep running",
                           help: "Apps that Quit All Other Apps leaves open, by bundle identifier (com.apple.Music). The app you are using, Finder and Monocle always stay open.",
                           kind: .table(columns: ["App (bundle identifier)"]),
                           get: { .array(options().keepRunning.map { .array([.string($0)]) }) },
                           set: { v in
                               let ids = (v.arrayValue ?? []).compactMap { $0.arrayValue?.first?.stringValue }
                               change { $0.keepRunning = RunningAppsOptions.cleaned(ids) }
                           })]
        })
        return provider
    }
}
