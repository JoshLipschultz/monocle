import Foundation
import MonocleCore

/// STUB. The file index provider (SPEC 4): crawls `settings.indexedFolders` with the exclusion rules,
/// keeps the index current with file-level FSEvents (saving the last event id so a relaunch
/// catches up), and answers queries from a `MatchEngine(config: .files)`.
///
/// When filled in, `register` should:
/// - `registrar.add(provider:)` a provider with id "files" issuing `.file` and `.folder` items whose
///   `ItemID.key` is the path (stable across reindexing; the learning store persists it);
/// - `registrar.provide(IndexStatusSource.self, ...)` so the index window can show per-folder
///   counts, folders macOS denied, and force a rescan;
/// - keep its event id and any cache under `registrar.storage.moduleDirectory("Files")`.
/// Files with no usage history are ordered by modified date (SPEC 13): put the date (days since
/// 1970, say) in `Candidate.tieBreak`, which orders equal scores within a kind and never
/// outvotes the text score.
///
/// This file is the module's entry point: the app's composition root already lists
/// `FilesModule` and calls `register(in:)` at launch, so filling the module in needs no
/// change outside Sources/MonocleFiles and Tests/MonocleFilesTests (see docs/MODULE_GUIDE.md).
public enum FilesModule: MonocleModule {
    public static let moduleName = "Files"
    /// false until the module is implemented. Flip it when `register` starts doing real work.
    public static let isImplemented = false

    public static func register(in registrar: ModuleRegistrar) {
        // Nothing yet.
    }
}
