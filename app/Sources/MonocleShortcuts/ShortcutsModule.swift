import AppKit
import Foundation
import MonocleCore

/// What the module takes from the machine. `live` is built only by `ShortcutsModule.register(in:)`;
/// tests pass fakes, so no test lists the user's library or runs a shortcut.
struct ShortcutsEnvironment {
    var lister: any ShortcutsListing
    var runner: any ShortcutsRunning
    /// The clipboard's text, for "Run with Clipboard as Input" (read only when that is chosen).
    var clipboardText: @MainActor () -> String?
    /// Where each run's private folder is made.
    var temporaryDirectory: URL
    /// The one icon every shortcut row shows: the tool exposes no glyph or colour per shortcut.
    var icon: ItemIcon

    static let shortcutsApp = "/System/Applications/Shortcuts.app"

    @MainActor static var live: ShortcutsEnvironment {
        let cli = ShortcutsCLI()
        return ShortcutsEnvironment(lister: cli, runner: cli,
                                    clipboardText: { NSPasteboard.general.string(forType: .string) },
                                    temporaryDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true),
                                    icon: .fileIcon(path: shortcutsApp))
    }
}

/// The user's Shortcuts (design/WAVE6.md, shortcuts-items).
///
/// `register` adds:
/// - the provider "shortcuts", issuing `.shortcut` rows (one per shortcut, id = its UUID), found
///   by name and under the "sc" scope ("Shortcuts"); the library is listed by the `shortcuts`
///   tool off the main thread at launch and when the panel shows, at most once a minute;
/// - the rows' actions: Run (Return; the panel hides and the run goes on in the background, ended
///   after 60 s), Run and Copy Result, Run with Clipboard as Input, Edit in Shortcuts, Copy Name;
/// - the rows that report a run that ended in the background (`ShortcutNotices`);
/// - `SubjectInputTarget`: with Instant Send's files or text held, Return on a shortcut runs it
///   with them as its input.
public enum ShortcutsModule: MonocleModule {
    public static let moduleName = "Shortcuts"

    /// Among equal scores, just below applications.
    static let kindRank = 1

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, environment: .live)
    }

    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar, environment: ShortcutsEnvironment) -> ShortcutsProvider {
        let notices = ShortcutNotices()
        let provider = ShortcutsProvider(lister: environment.lister, clock: registrar.clock, icon: environment.icon,
                                         notices: notices)
        let runs = ShortcutRuns(runner: environment.runner, temporaryDirectory: environment.temporaryDirectory, notices: notices)
        registrar.add(provider: provider)
        registrar.setKindRank(kindRank, for: .shortcut)
        registrar.setKindRank(0, for: .shortcutFailure)
        registrar.setKindRank(0, for: .shortcutResult)
        registrar.add(actions: ShortcutsActions(provider: provider, runs: runs, clipboardText: environment.clipboardText),
                      for: [.shortcut, .shortcutFailure, .shortcutResult])
        registrar.provide(SubjectInputTarget.self, ShortcutsSendTarget(provider: provider, runs: runs))
        // The notice rows' trailing text: why a run failed ("Timed out after 60 seconds"; Return
        // opens it in Shortcuts), or what Return does with a result ("Copy Result").
        for kind in [ItemKind.shortcutFailure, .shortcutResult] {
            registrar.add(rowDetail: { $0.subtitle }, for: kind)
        }
        return provider
    }
}
