import Foundation

/// A project row's branch, for the row's trailing text (`ModuleRegistrar.add(rowDetail:for:)`)
/// and the Tab list's Copy Branch Name.
///
/// The answer is kept with HEAD's modification date and checked once per show of the panel: HEAD
/// is looked at with one `stat`, and read again (one small read) only when its date changed.
///
/// Drawing never touches the disk (SPEC 14): `cachedHead` answers from memory, and the first
/// time a row is drawn after a show it queues the row's check. The rows of one draw are checked
/// together, off the main thread, and `onChange` asks for a redraw when a branch differs from the
/// one drawn. A repository on a sleeping disk or a network share then delays its branch, never a
/// keystroke. Rows that are never drawn are never read. `head(ofRepository:)` reads at once, for
/// the Tab list, which is not on the keystroke path.
@MainActor
final class BranchReader {
    /// What is known of one repository's HEAD.
    struct Entry: Sendable {
        var headPath: String?
        var modified: Date?
        var head: GitHead?
        var checkedShow: Int
    }

    private var entries: [String: Entry] = [:]
    private var show = 0
    /// Repositories drawn this show whose check has not started yet.
    private var queued: [String] = []
    /// Repositories whose background check is queued or under way: marked checked, not yet known.
    private var pending: Set<String> = []
    /// HEAD files read so far (for tests: rows that were never drawn cost none).
    private(set) var reads = 0
    /// The background check under way, if any (tests wait on it).
    private(set) var refreshTask: Task<Void, Never>?
    /// A checked branch differs from what was drawn: the rows are drawn again.
    var onChange: (@MainActor () -> Void)?

    /// The panel was shown: what is kept is checked against the disk again, once per row.
    func launcherDidShow() { show += 1 }

    /// The HEAD of the repository at `path`, read now when it was not checked this show, or nil
    /// when it cannot be read.
    func head(ofRepository path: String) -> GitHead? {
        if let entry = entries[path], entry.checkedShow == show, !pending.contains(path) { return entry.head }
        let (entry, didRead) = Self.check(entries[path] ?? Entry(checkedShow: show), ofRepository: path)
        if didRead { reads += 1 }
        entries[path] = Entry(headPath: entry.headPath, modified: entry.modified, head: entry.head, checkedShow: show)
        return entry.head
    }

    /// What is known of the repository's HEAD, from memory alone. When it was not checked this
    /// show, the check is queued and runs in the background with the rest of this draw's rows.
    func cachedHead(ofRepository path: String) -> GitHead? {
        let entry = entries[path]
        if entry?.checkedShow != show {
            var marked = entry ?? Entry(checkedShow: show)
            marked.checkedShow = show
            entries[path] = marked
            queued.append(path)
            pending.insert(path)
            scheduleCheck()
        }
        return entry?.head
    }

    /// Starts the background check of the queued rows after the draw that queued them, so one
    /// draw's rows go together. A check already under way takes the next batch when it ends.
    private func scheduleCheck() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while let self, !self.queued.isEmpty {
                let batch = self.queued.compactMap { path in self.entries[path].map { (path, $0) } }
                self.queued.removeAll()
                let checked = await Task.detached(priority: .utility) {
                    batch.map { path, entry in (path, BranchReader.check(entry, ofRepository: path)) }
                }.value
                var changed = false
                for (path, (entry, didRead)) in checked {
                    if didRead { self.reads += 1 }
                    self.pending.remove(path)
                    // Forgotten meanwhile (`keep(only:)`): the repository is no longer listed.
                    guard let old = self.entries[path] else { continue }
                    if old.head != entry.head { changed = true }
                    self.entries[path] = Entry(headPath: entry.headPath, modified: entry.modified, head: entry.head,
                                               checkedShow: old.checkedShow)
                }
                if changed { self.onChange?() }
            }
            self?.refreshTask = nil
        }
    }

    /// One look at the disk: finds the git folder if not known yet, `stat`s HEAD, and reads it
    /// when its date changed. Runs on any thread.
    nonisolated static func check(_ start: Entry, ofRepository path: String) -> (entry: Entry, didRead: Bool) {
        var entry = start
        if entry.headPath == nil {
            entry.headPath = GitMetadata.gitDirectory(ofRepository: path).map { ($0 as NSString).appendingPathComponent("HEAD") }
        }
        guard let headPath = entry.headPath else {
            entry.head = nil
            return (entry, false)
        }
        let modified = (try? FileManager.default.attributesOfItem(atPath: headPath))?[.modificationDate] as? Date
        guard modified == nil || modified != entry.modified else { return (entry, false) }
        entry.head = GitMetadata.read(headPath, limit: GitMetadata.maxSmallFile).flatMap(GitMetadata.parseHead)
        entry.modified = modified
        // A HEAD that is gone may be back under another git folder (a worktree recreated).
        if modified == nil { entry.headPath = nil }
        return (entry, true)
    }

    /// Repositories no longer listed are forgotten.
    func keep(only paths: Set<String>) {
        entries = entries.filter { paths.contains($0.key) }
        queued.removeAll { !paths.contains($0) }
        pending.formIntersection(paths)
    }
}
