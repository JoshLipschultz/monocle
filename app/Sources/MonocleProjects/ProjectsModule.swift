import AppKit
import Foundation
import MonocleCore

/// What the module takes from the machine. `live` is built only by `ProjectsModule.register(in:)`;
/// tests pass fixed answers and temporary folders.
struct ProjectsEnvironment {
    /// The home folder, for "~" in the project folders and the Browse Into text.
    var home: String
    /// The installed application with this bundle identifier, or nil (a Launch Services lookup,
    /// made when an action list is built, never on a keystroke).
    var applicationURL: @MainActor (String) -> URL?
    /// The application Open in Terminal hands the folder to.
    var terminalApplication: @MainActor () -> URL?
    /// Finds the repositories in the project folders; called off the main thread.
    var scan: @Sendable ([String]) -> [String]

    @MainActor static func live(settings: SettingsStore) -> ProjectsEnvironment {
        ProjectsEnvironment(
            home: NSHomeDirectory(),
            applicationURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
            terminalApplication: {
                // The app MonocleActions' Open in Terminal uses (`modules.Actions.terminalApplication`).
                let chosen = (settings.settings.moduleSettings("Actions", as: TerminalChoice.self)?.terminalApplication ?? "")
                let expanded = (chosen.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
                for path in [expanded, ProjectApps.defaultTerminal] where !path.isEmpty && FileManager.default.fileExists(atPath: path) {
                    return URL(fileURLWithPath: path, isDirectory: true)
                }
                return nil
            },
            scan: { ProjectScanner.scan(roots: $0) })
    }

    /// The one key of MonocleActions' settings this module reads.
    struct TerminalChoice: Decodable { var terminalApplication: String? }
}

/// Developer projects (design/WAVE6.md, dev-projects).
///
/// `register` adds:
/// - the provider "projects", issuing `.project` rows (id = the folder's path) for the folders
///   that hold a git repository: those the file index flagged, and those found in the project
///   folders of the settings; while it runs, file search leaves out the same folders' plain
///   folder rows;
/// - the "cc" scope ("Claude Code"), in which Return starts a Claude Code session;
/// - the rows' actions (`ProjectActions`) and their trailing text, the branch, read for rows on
///   screen only (`BranchReader`);
/// - the "Projects" settings page: Open projects in, Project folders.
public enum ProjectsModule: MonocleModule {
    public static let moduleName = "Projects"

    /// Among equal scores, just above folders (20).
    static let kindRank = 19
    /// "Open projects in" left to the module (`ProjectsOptions.openIn` nil).
    static let automaticTitle = "Automatic"

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, environment: .live(settings: registrar.settings))
    }

    @MainActor @discardableResult
    static func register(in registrar: ModuleRegistrar, environment: ProjectsEnvironment) -> ProjectsProvider {
        let settings = registrar.settings
        let provider = ProjectsProvider(settings: settings, clock: registrar.clock, environment: environment,
                                        repositorySource: { [weak registrar] in registrar?.service(RepositoryFolderSource.self) })
        registrar.add(provider: provider)
        registrar.setKindRank(kindRank, for: .project)
        registrar.add(actions: ProjectActions(provider: provider, settings: settings, environment: environment), for: [.project],
                      priority: ProjectActions.priority)
        registrar.add(rowDetail: { [weak provider] item in provider?.branchText(for: item) ?? "" }, for: .project)

        func change(_ edit: (inout ProjectsOptions) -> Void) {
            var o = ProjectsOptions.read(settings.settings)
            edit(&o)
            settings.update { $0.setModuleSettings(moduleName, o) }
        }
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Projects", symbol: "hammer") {
            let options = ProjectsOptions.read(settings.settings)
            // Only what can open a project here (Finder always), plus the one chosen if it has
            // since been removed, so the page shows the setting as it is.
            let openers = ProjectOpener.allCases.filter { opener in
                opener == options.openIn || opener.bundleIdentifier.map { environment.applicationURL($0) != nil } ?? true
            }
            return [
                SettingsField(id: "openIn", label: "Open projects in",
                              help: "What Return does on a project. Automatic is Claude Code when Claude is installed, otherwise Finder. Type cc and a space to start Claude Code in any project.",
                              kind: .choice([automaticTitle] + openers.map(\.title)),
                              get: { .string(options.openIn?.title ?? automaticTitle) },
                              set: { v in
                                  if v.stringValue == automaticTitle { return change { $0.openIn = nil } }
                                  guard let opener = ProjectOpener.allCases.first(where: { $0.title == v.stringValue }) else { return }
                                  change { $0.openIn = opener }
                              }),
                SettingsField(id: "folders", label: "Project folders",
                              help: "Repositories in these folders, up to two folders down, are listed even with file search off. Those in the indexed folders are always listed.",
                              kind: .table(columns: ["Folder"]),
                              get: { .array(options.folders.map { .array([.string($0)]) }) },
                              set: { v in
                                  let rows = v.arrayValue ?? []
                                  change { $0.folders = rows.compactMap { $0.arrayValue?.first?.stringValue } }
                              }),
                SettingsField(id: "count", label: "Projects", kind: .info,
                              get: { .string(provider.items.count == 1 ? "1 project" : "\(provider.items.count) projects") }),
            ]
        })
        return provider
    }
}
