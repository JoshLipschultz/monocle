import Foundation
import MonocleCore
import ActionsKit

/// Contextual actions (SPEC 4): what Tab lists for an app, a file or a folder, and what Return
/// runs on a file or folder. The catalogue, availability, order and confirmation wording are
/// ActionsKit's; `ContextualActions` maps them onto MonocleCore's `Action` and `ActionHost`.
///
/// - Files: Open (default), Show in Finder, Open With…, Quick Look, Copy Path, Copy, Copy Name,
///   Get Info, Move to Trash (asks first).
/// - Folders: Open (default), Browse Into (`BrowseQuery`), Show in Finder, Open With…,
///   Quick Look, Open in Terminal, Copy Path, Copy, Copy Name, Get Info, Move to Trash.
/// - Apps, after MonocleApps' Open and Show in Finder: Show Info, Copy Bundle Identifier,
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
        let settings = registrar.settings
        func options() -> Options { settings.settings.moduleSettings(moduleName, as: Options.self) ?? Options() }

        let provider = ContextualActions(
            terminalApplication: { options().resolvedTerminal { FileManager.default.fileExists(atPath: $0) } })
        registrar.add(actions: provider, for: [.file, .folder, .app])

        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Actions", symbol: "bolt") {
            [SettingsField(id: "terminalApplication", label: "Open in Terminal uses",
                           help: "The application that opens a folder for Open in Terminal. Leave empty for Terminal.",
                           kind: .text(placeholder: Options.defaultTerminal),
                           get: { .string(options().terminalApplication) },
                           set: { value in
                               var edited = options()
                               let text = (value.stringValue ?? "").trimmingCharacters(in: .whitespaces)
                               edited.terminalApplication = text.isEmpty ? Options.defaultTerminal : text
                               _ = settings.update { $0.setModuleSettings(moduleName, edited) }
                           })]
        })
    }
}
