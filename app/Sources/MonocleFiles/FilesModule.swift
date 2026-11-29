import Foundation
import MonocleCore

/// File and folder search (SPEC 4).
///
/// `register` adds:
/// - the provider "files", issuing `.file` and `.folder` rows whose `ItemID.key` is the path.
///   It answers from memory inside the keystroke; FileIndexKit crawls, keeps a snapshot under
///   `storage.moduleDirectory("Files")` and follows FSEvents on its own queue;
/// - the `IndexStatusSource` service for the Index tab and the first-run step: the master
///   switch (`isEnabled` / `setEnabled`), per-folder counts, scanning, denied, and what is wrong
///   with a folder. The module has no settings page of its own: everything about file search is
///   on the Index tab.
/// - `RepositoryFolderSource` (the same object): the indexed folders that hold a ".git", which
///   MonocleProjects lists as project rows (their own folder rows are then left out of search);
/// - `ExcludedFolderSource` (the same object): what each excluded folder hides (SPEC 22), and
///   "Exclude from Index…" in a folder's Tab list (`ExcludeFolderActions`, asks first).
///
/// **File search is off until the user turns it on** (`modules.Files.enabled` in
/// settings.json, written by `setEnabled`). Registering and starting the module with the
/// switch off reads nothing from the user's folders, creates no index and writes no file:
/// macOS asks for access to Desktop, Documents and Downloads at the moment the switch is
/// turned on, and the Index tab and the first-run step say so.
///
/// Folders and exclusion rules are the app's own settings (`Settings.indexedFolders`,
/// `Settings.exclusions`), edited on the Index tab; the provider follows them through the store.
/// Open, Show in Finder, Browse Into and the rest are MonocleActions'; this module issues rows.
public enum FilesModule: MonocleModule {
    public static let moduleName = "Files"
    public static let isImplemented = true

    public static func register(in registrar: ModuleRegistrar) {
        install(in: registrar, environment: .live)
    }

    /// Registration over a given environment; tests pass one built on temporary folders.
    @MainActor @discardableResult
    static func install(in registrar: ModuleRegistrar, environment: FilesEnvironment) -> FilesProvider {
        let provider = FilesProvider(settings: registrar.settings, storage: registrar.storage, clock: registrar.clock,
                                     environment: environment)
        registrar.add(provider: provider)
        registrar.provide(IndexStatusSource.self, provider)
        registrar.provide(ExcludedFolderSource.self, provider)
        // Move to…'s destinations, and the catalogue following a move at once (SPEC 24).
        registrar.provide(FolderIndex.self, provider)
        // The folders that hold a repository, for MonocleProjects (dev-projects).
        registrar.provide(RepositoryFolderSource.self, provider)
        // "Exclude from Index…" on folder rows (SPEC 22); Open and the rest are MonocleActions'.
        registrar.add(actions: ExcludeFolderActions(provider: provider), for: [.folder, .project])
        // Return on "Files aren’t searched" and "<Folder> isn’t readable" (SPEC 24).
        registrar.add(actions: NoMatchReasonActions(showFolders: { [weak registrar] in
            registrar?.settingsPresenter?.showIndexAndKeywords(page: .folders)
        }), for: [.noMatchReason])
        return provider
    }
}
