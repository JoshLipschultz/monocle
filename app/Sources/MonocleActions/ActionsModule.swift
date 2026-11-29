import Foundation
import MonocleCore
import ActionsKit

/// Contextual actions (SPEC 4): what Tab lists for an app, a file or a folder, and what Return
/// runs on a file or folder. The catalogue, availability, order and confirmation wording are
/// ActionsKit's; `ContextualActions` maps them onto MonocleCore's `Action` and `ActionHost`.
///
/// - Files: Open (default), Show in Finder, Open With…, Quick Look, Copy Path, Copy, Copy Name,
///   Get Info, Move to Trash (asks first). After Show in Finder: Move to…, Copy to… and Make
///   Alias in… (`FileFiling`), for folders too.
/// - Folders: Open (default), Browse Into (`BrowseQuery`), Show in Finder, Open With…,
///   Quick Look, Open in Terminal, Copy Path, Copy, Copy Name, Get Info, Move to Trash.
/// - Apps, after MonocleApps' Open and Show in Finder: Get Info, Copy Bundle Identifier,
///   Copy Path, and, while the app runs, Hide, Quit and Force Quit (asks first). Never a
///   default there.
///
/// This file is the module's entry point: the app's composition root lists `ActionsModule`
/// and calls `register(in:)` at launch.
public enum ActionsModule: MonocleModule {
    public static let moduleName = "Actions"
    public static let isImplemented = true

    /// `Settings.modules["Actions"]`.
    public struct Options: Codable, Equatable, Sendable {
        public static let defaultTerminal = "/System/Applications/Utilities/Terminal.app"
        /// The application Open in Terminal hands the folder to (a path, "~" allowed).
        public var terminalApplication: String

        public init(terminalApplication: String = Options.defaultTerminal) { self.terminalApplication = terminalApplication }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            terminalApplication = (try? values.decode(String.self, forKey: .terminalApplication)) ?? Options.defaultTerminal
        }

        /// The application bundle to use: the one set if it is there, else Terminal, else none.
        /// `exists` is injected so tests never look at the real disk.
        public func resolvedTerminal(exists: (String) -> Bool) -> URL? {
            let chosen = (terminalApplication.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
            for path in [chosen, Options.defaultTerminal] where !path.isEmpty && exists(path) {
                return URL(fileURLWithPath: path)
            }
            return nil
        }
    }

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, home: NSHomeDirectory(), exists: { FileManager.default.fileExists(atPath: $0) })
    }

    /// `register` with the home folder (for "~" in subtitles and in the Browse Into text) and
    /// the "is this application there" question given, so a test names its own made-up home
    /// folder and never looks at the disk.
    @MainActor
    static func register(in registrar: ModuleRegistrar, home: String, exists: @escaping @MainActor (String) -> Bool) {
        let settings = registrar.settings
        func options() -> Options { settings.settings.moduleSettings(moduleName, as: Options.self) ?? Options() }

        // The destinations are the file index's folders, looked up when a list is shown.
        let filing = FileFiling(index: { [weak registrar] in registrar?.service(FolderIndex.self) },
                                now: { [clock = registrar.clock] in clock.now() })
        let provider = ContextualActions(terminalApplication: { options().resolvedTerminal { exists($0) } }, home: home,
                                         filing: filing)
        registrar.add(actions: provider, for: [.file, .folder, .app, .project])

        // The page's one setting is about folder rows, which come from the file index. Until a
        // module provides one (`IndexStatusSource`) the page has no fields, and the settings
        // window leaves a page without fields out.
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: settingsTitle, symbol: "terminal") { [weak registrar] in
            guard registrar?.service(IndexStatusSource.self) != nil else { return [] }
            return [SettingsField(id: "terminalApplication", label: "Open folders in",
                           help: "The app that Open in Terminal uses.",
                           // The default's path: the control shows that app, as itself, while none is chosen.
                           kind: .application(placeholder: Options.defaultTerminal),
                           // Terminal itself is "none chosen", so the control shows the placeholder and no Use Default.
                           get: { .string(shownTerminal(options())) },
                           set: { value in
                               var edited = options()
                               let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespaces)
                               edited.terminalApplication = text.isEmpty ? Options.defaultTerminal : text
                               _ = settings.update { $0.setModuleSettings(moduleName, edited) }
                           })]
        })
    }

    /// The page's name in the settings window: the action its one setting is for. (Not "Files &
    /// Folders": file search is on its own tab, and that is the name of a macOS privacy pane.)
    static let settingsTitle = "Open in Terminal"

    /// The path the Terminal control shows: none while the default is in use.
    static func shownTerminal(_ options: Options) -> String {
        options.terminalApplication == Options.defaultTerminal ? "" : options.terminalApplication
    }
}
