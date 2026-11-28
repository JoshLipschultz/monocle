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
///   counts, folders macOS denied, and force a rescan. `IndexFolderStatus.path` is the folder
///   exactly as written in `Settings.indexedFolders` ("~/Desktop"); call `onChange` when a count
///   or a scanning state changes;
/// - keep its event id and any cache under `registrar.storage.moduleDirectory("Files")`.
///
/// **Answer from the synchronous `query(_:into:)`, not from `queryStream`.** Crawl and build the
/// `MatchEngine` in the background, then install it on the main actor; 56,000 names take about a
/// millisecond per keystroke (SPEC 12). A streamed row can never displace a row that is already
/// shown and every keystroke starts again from the synchronous rows, so a stream-only file index
/// would empty and refill the list on every key (see `Provider`).
///
/// **Modified date (SPEC 13, "modified date orders files with no history").** Give every slot its
/// date as the engine priority, `engine.add(name, priority: TieBreak.days(modified))` (or
/// `build(names:priorities:)`, `setPriority(_:to:)` when a file changes), and put the same number
/// in the row: `Candidate(item:score:tieBreak: TieBreak.value(provider: days))`. The engine orders
/// equal scores by it BEFORE cutting to 50, so the newest files survive the cut; the pipeline uses
/// it the same way across providers. Never fold the date into `score`.
///
/// **Learned picks beyond the top 50.** Implement `candidate(for:query:)` with
/// `engine.score(query.text, slot:)` (see `AppsProvider`), and `item(for:)`.
///
/// **Index changes.** Apply a batch of FSEvents to the engine (`add`, `remove`, `rename`,
/// `setPriority`), then call `host.indexDidChange(id)` ONCE for the batch. It is cheap and never
/// moves the selected row. Folder and exclusion edits do not arrive through `ProviderHost`
/// (`host.settings` is a snapshot): keep the registrar and use `registrar.settings.observe`.
///
/// **Browse Into.** Declare `BrowseQuery.keywords` as this provider's `keywords`. When
/// `BrowseQuery.parse(query)` returns a folder, list that folder's children whose names match
/// the filter (all of them when it is empty) instead of searching the index. MonocleActions puts
/// `BrowseQuery.text(forFolder:)` in the search field; nothing else needs agreeing.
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
