import Foundation

/// Move to…, Copy to… and Make Alias in… (SPEC 24, design/WAVE6.md "move-copy-to-folder"): the
/// rows, the destination list, name clashes, the success notice with its Undo, and the failure
/// notices. Shared by the Tab list of file and folder rows (MonocleActions) and Instant Send's
/// folder targets (MonocleSelection), which is why it lives in Core: feature modules do not
/// link one another.
///
/// Everything that touches the disk goes through the `ActionHost` filing methods, so tests run
/// against a recording host or a host over temporary folders. The destinations come from the
/// file index in memory (`FolderIndex`), asked when a list is shown, never per keystroke.
@MainActor
public final class FileFiling {
    /// The learning key the chosen destinations are recorded under, as picks of the folder.
    /// Nothing about the filed item is stored.
    public static let destinationQuery = "monocle.dest"
    /// How many recent destinations lead the list while nothing is typed.
    public static let recentLimit = 8

    public static let moveToID = ActionID(rawValue: "filing.moveTo")
    public static let copyToID = ActionID(rawValue: "filing.copyTo")
    public static let aliasInID = ActionID(rawValue: "filing.aliasIn")
    static let undoID = ActionID(rawValue: "filing.undo")

    private let index: @MainActor () -> (any FolderIndex)?
    private let now: @MainActor () -> Date

    /// - Parameters:
    ///   - index: the file index, looked up when needed (nil while file search is off: no list,
    ///     and nothing to update after a move).
    ///   - now: the time a destination pick is recorded with.
    public init(index: @escaping @MainActor () -> (any FolderIndex)?, now: @escaping @MainActor () -> Date = { Date() }) {
        self.index = index
        self.now = now
    }

    // MARK: The rows on a file or folder

    /// 'Move to…', 'Copy to…', 'Make Alias in…', each opening the destination list. On a file,
    /// a folder, or a project (a repository folder).
    public func rowActions(for item: Item) -> [Action] {
        // A project row is its repository's folder (MonocleProjects).
        guard item.kind == .file || item.kind == .folder || item.kind == .project,
              let url = item.payload.fileURL, url.isFileURL else { return [] }
        let rows: [(ActionID, FilingOperation, String, String)] = [
            // The design's "folder.badge.arrow" is not a system symbol; this is the nearest that is.
            (FileFiling.moveToID, .move, "Move to\u{2026}", "arrow.forward.folder"),
            (FileFiling.copyToID, .copy, "Copy to\u{2026}", "doc.on.doc"),
            (FileFiling.aliasInID, .alias, "Make Alias in\u{2026}", "arrowshape.turn.up.right"),
        ]
        let name = url.lastPathComponent
        let isFolder = item.kind != .file
        return rows.map { id, operation, title, symbol in
            Action(id: id, title: title, icon: .symbol(symbol), countsAsPick: false, opensList: true) { [self] context in
                // Without the index there is nothing to list; with it, every folder may be left out.
                guard index() != nil else { return .failed("Turn on file search to choose a folder") }
                let list = destinations(for: url, isFolder: isFolder, operation: operation, ranker: context.host.ranker)
                guard !list.isEmpty else { return .failed("No other folders are indexed") }
                return .showActions(title: FileFiling.listTitle(operation, name: name), actions: list)
            }
        }
    }

    /// The destination list's title, a sentence: 'Move “Report.pdf” to…'.
    static func listTitle(_ operation: FilingOperation, name: String) -> String {
        switch operation {
        case .move: return "Move \u{201C}\(name)\u{201D} to\u{2026}"
        case .copy: return "Copy \u{201C}\(name)\u{201D} to\u{2026}"
        case .alias: return "Make Alias of \u{201C}\(name)\u{201D} in\u{2026}"
        }
    }

    // MARK: The destination list

    /// The indexed folders `source` can go to, recent destinations first (up to `recentLimit`,
    /// most recent first), then the rest by name. Never the folder it is in, nor, for a folder,
    /// the folder itself or anything inside it. Typing filters them with the launcher's matcher.
    /// With `within`, only that folder's own subfolders, by name (Right arrow on a destination).
    /// Built when the list opens, never per keystroke: one row per indexed folder.
    public func destinations(for source: URL, isFolder: Bool, operation: FilingOperation, ranker: any Ranker,
                             within: URL? = nil) -> [Action] {
        guard let index = index() else { return [] }
        // The index spells paths with links resolved (/private/var, not /var): so does this.
        let sourcePaths = FileFiling.pathSpellings(source)
        let parentPaths = FileFiling.pathSpellings(source.deletingLastPathComponent())
        let insides = sourcePaths.map { $0.hasSuffix("/") ? $0 : $0 + "/" }
        let withinPath = within.map { FileFiling.canonicalPath($0) }
        var folders: [Item] = []
        var byID: [ItemID: Int] = [:]
        // Plain path strings per folder, no URL arithmetic: the index's paths are canonical
        // already, and this loop runs once per indexed folder.
        var paths: [String] = []
        for folder in index.folderItems() {
            let item = folder.item, path = folder.path
            if parentPaths.contains(path) { continue }
            if isFolder, sourcePaths.contains(path) || insides.contains(where: { path.hasPrefix($0) }) { continue }
            if let withinPath, (path as NSString).deletingLastPathComponent != withinPath { continue }
            byID[item.id] = folders.count
            folders.append(item)
            paths.append(path)
        }
        var ordered: [Int] = []
        var used = Set<Int>()
        if within == nil {
            for id in ranker.recentPicks(forQuery: FileFiling.destinationQuery, limit: FileFiling.recentLimit) {
                guard let i = byID[id], used.insert(i).inserted else { continue }
                ordered.append(i)
            }
        }
        // Finder's order: 'Invoices 2' before 'Invoices 10'.
        ordered += folders.indices.filter { !used.contains($0) }
            .sorted { folders[$0].title.localizedStandardCompare(folders[$1].title) == .orderedAscending }
        let name = source.lastPathComponent
        return ordered.map {
            destinationAction(folders[$0], path: paths[$0], source: source, name: name, isFolder: isFolder, operation: operation)
        }
    }

    /// One destination. `distinguisher` is the folder's parent name, drawn only when two
    /// destinations share a title. Not a pick of the filed item: the folder is learned under
    /// `destinationQuery` once the filing is done (`completed`).
    private func destinationAction(_ folder: Item, path: String, source: URL, name: String, isFolder: Bool,
                                   operation: FilingOperation) -> Action {
        let folderURL = folder.payload.fileURL ?? URL(fileURLWithPath: "/")
        var action = Action(id: ActionID(rawValue: "filing.dest:" + path), title: folder.title,
                            icon: folder.icon, countsAsPick: false) { [self] context in
            perform(operation, [source], into: folderURL, host: context.host, updates: context.updateNotice)
        }
        action.distinguisher = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        action.sentence = "\(name) \u{2192} \(FileFiling.verbPhrase(operation)) \u{2192} \(folder.title)"
        action.browse = { [self] context in
            .showActions(title: "Folders in \u{201C}\(folder.title)\u{201D}",
                         actions: destinations(for: source, isFolder: isFolder, operation: operation, ranker: context.host.ranker,
                                               within: folderURL))
        }
        return action
    }

    /// 'Move to', 'Copy to', 'Make Alias in': the middle of a destination's sentence.
    static func verbPhrase(_ operation: FilingOperation) -> String {
        switch operation {
        case .move: return "Move to"
        case .copy: return "Copy to"
        case .alias: return "Make Alias in"
        }
    }

    static let destinationActionID = ActionID(rawValue: "filing.destination")

    // MARK: Instant Send's folder targets

    /// 'Move to “Projects”', 'Copy to “Projects”', 'Make Alias in “Projects”', each asking
    /// first: the list Return on a folder offers while files are held. `name` is how the items
    /// are named in the questions ('“Report.pdf”', '3 items').
    public func actions(files: [URL], into folder: URL, name: String) -> [Action] {
        let folderName = folder.lastPathComponent
        let parents = Set(files.map { $0.deletingLastPathComponent().standardizedFileURL.path })
        let from = parents.count == 1 ? URL(fileURLWithPath: parents.first!).lastPathComponent : nil
        func make(_ operation: FilingOperation) -> Action {
            let (id, verb, symbol): (String, String, String)
            switch operation {
            case .move: (id, verb, symbol) = ("filing.moveHere", "Move", "folder")
            case .copy: (id, verb, symbol) = ("filing.copyHere", "Copy", "plus.square.on.square")
            case .alias: (id, verb, symbol) = ("filing.aliasHere", "Make Alias", "arrowshape.turn.up.right")
            }
            let question = operation == .alias ? "Make an alias of \(name) in \u{201C}\(folderName)\u{201D}?"
                                               : "\(verb) \(name) to \u{201C}\(folderName)\u{201D}?"
            let detail = operation == .move ? (from.map { "It will no longer be in \u{201C}\($0)\u{201D}." } ?? "")
                                            : "The original stays where it is."
            return Action(id: ActionID(rawValue: id), title: "\(FileFiling.verbPhrase(operation)) \u{201C}\(folderName)\u{201D}",
                          subtitle: question.dropLast().description, icon: .symbol(symbol),
                          needsConfirmation: true, confirmationMessage: question, confirmationDetail: detail,
                          confirmationButton: verb) { [self] context in
                perform(operation, files, into: folder, host: context.host, updates: context.updateNotice)
            }
        }
        return [make(.move), make(.copy), make(.alias)]
    }

    /// What ⌘Return, ⌥Return and ⌘⌥Return do on a folder at once (no list, no question): move,
    /// copy, make an alias. nil for any other keys.
    public static func operation(for modifiers: ActionModifiers) -> FilingOperation? {
        switch modifiers.intersection([.command, .option, .shift, .control]) {
        case [.command]: return .move
        case [.option]: return .copy
        case [.command, .option]: return .alias
        default: return nil
        }
    }

    // MARK: Doing it

    /// What happens when a name is already taken in the folder.
    public enum ClashChoice: Sendable, Equatable {
        /// The item in the way goes to the Trash first (so Undo can bring it back).
        case replace
        /// Finder's naming: 'Report 2.pdf'.
        case keepBoth
    }

    /// Files the items into `folder`. A name already there gives the choice Replace / Keep Both /
    /// Stop first; then a success notice with Undo, or a failure notice that says why. Work that
    /// goes on in the background (a large copy, a move to another disk) answers a notice that it
    /// started, then reports its progress and its end through `updates`.
    ///
    /// Items already in the folder are left where they are (a move or a copy there would clash
    /// with itself); two items that would take the same name are refused, never one put over
    /// the other.
    public func perform(_ operation: FilingOperation, _ sources: [URL], into folder: URL, host: any ActionHost,
                        clash: ClashChoice? = nil, updates: NoticeUpdate? = nil) -> ActionOutcome {
        let folderName = folder.lastPathComponent
        guard let state = host.filingState(of: sources, in: folder) else { return .failed(FileFiling.message(.unsupported, operation, folder)) }
        if let gone = state.missing.first { return .failed(FileFiling.message(.sourceMissing(gone), operation, folder)) }
        guard state.folderExists else { return .failed(FileFiling.message(.folderMissing, operation, folder)) }
        guard state.folderWritable else { return failure(.readOnly, operation, folder) }

        // An alias beside its original is a Finder alias like any other; a move or a copy of an
        // item onto itself is not something to do.
        let folderPath = FileFiling.canonicalPath(folder)
        let toFile = operation == .alias ? sources
            : sources.filter { FileFiling.canonicalPath($0.deletingLastPathComponent()) != folderPath }
        guard !toFile.isEmpty else { return .failed(FileFiling.message(.alreadyThere, operation, folder)) }
        if operation == .move, let stuck = state.unmovable.first(where: toFile.contains) {
            return failure(.unmovable(stuck), operation, folder)
        }

        let fold: (String) -> String = state.caseSensitive ? { $0 } : { $0.folding(options: .caseInsensitive, locale: nil) }
        var seen = Set<String>()
        for source in toFile {
            let name = FileFiling.targetName(source, operation)
            if !seen.insert(fold(name)).inserted { return .failed(FileFiling.message(.sameName(name), operation, folder)) }
        }

        var taken = Set(state.namesInFolder.map(fold))
        var items: [FilingItem] = []
        var clashing: [String] = []
        for source in toFile {
            let name = FileFiling.targetName(source, operation)
            guard taken.contains(fold(name)) else {
                items.append(FilingItem(source: source, name: name))
                taken.insert(fold(name))
                continue
            }
            clashing.append(name)
            switch clash {
            case .replace?: items.append(FilingItem(source: source, name: name, replacesExisting: true))
            case .keepBoth?:
                // A folder (not a package) and an alias keep any dot in their name: 'My.Project 2',
                // 'a.txt alias 2'.
                let whole = operation == .alias || state.folders.contains(source.standardizedFileURL.path)
                let other = FileFiling.keepBothName(name, isDirectory: whole) { taken.contains(fold($0)) }
                items.append(FilingItem(source: source, name: other))
                taken.insert(fold(other))
            case nil: break
            }
        }
        if !clashing.isEmpty, clash == nil {
            return .showActions(title: FileFiling.clashTitle(clashing, folderName: folderName),
                                actions: clashActions(operation, toFile, into: folder, clashing: clashing))
        }

        let progress: @MainActor @Sendable (FilingProgress) -> Void = { [self] report in
            switch report {
            case .filing(let item, let total, let fraction):
                updates?(.success(FileFiling.progressMessage(operation, item: item, total: total, fraction: fraction),
                                  symbol: FileFiling.symbol(operation)))
            case .finished(.done(let record)):
                let notice = completed(record, ranker: host.ranker)
                updates?(notice)
            case .finished(.failed(let f)):
                Log.line("filing: work in the background failed (\(f.logLabel))")
                if let notice = failure(f, operation, folder).notice { updates?(notice) }
            case .finished(.started):
                break
            }
        }
        let result: FilingResult
        switch operation {
        case .move: result = host.moveItems(items, to: folder, progress: progress)
        case .copy: result = host.copyItems(items, to: folder, progress: progress)
        case .alias: result = host.makeAlias(items, in: folder)
        }
        switch result {
        case .done(let record):
            return .notice(completed(record, ranker: host.ranker))
        case .started:
            // The panel may close meanwhile; the end comes through `updates`.
            return .notice(.success(FileFiling.startedMessage(operation, folderName: folderName), symbol: FileFiling.symbol(operation)))
        case .failed(.nameTaken(let name)) where clash == nil:
            // A name the listing did not show turned up (or differs only in case on this disk):
            // the same choice as any clash, never a failure that offers nothing.
            return .showActions(title: FileFiling.clashTitle([name], folderName: folderName),
                                actions: clashActions(operation, toFile, into: folder, clashing: [name]))
        case .failed(let f):
            return failure(f, operation, folder)
        }
    }

    /// A filing is done: the index follows a move at once, the folder is learned as a
    /// destination, and the notice offers Undo.
    private func completed(_ record: FilingRecord, ranker: any Ranker) -> ActionNotice {
        if record.operation == .move, let index = index() {
            for item in record.items { index.applyMove(from: item.source, to: item.result) }
        }
        if let folder = index()?.folderItem(at: record.folder) {
            ranker.recordPick(PickEvent(query: FileFiling.destinationQuery, item: folder, position: 0, topItemID: nil,
                                        actionID: FileFiling.destinationActionID, date: now()))
        }
        return .success(FileFiling.successMessage(record.operation, folderName: record.folder.lastPathComponent),
                        undo: undoAction(record))
    }

    /// Replace “Report.pdf” / Keep Both / Stop.
    private func clashActions(_ operation: FilingOperation, _ sources: [URL], into folder: URL, clashing: [String]) -> [Action] {
        let what = clashing.count == 1 ? "\u{201C}\(clashing[0])\u{201D}" : "\(clashing.count) Items"
        return [
            Action(id: "filing.replace", title: "Replace \(what)", subtitle: "The one there now goes to the Trash",
                   icon: .symbol("arrow.triangle.2.circlepath"), countsAsPick: false) { [self] context in
                perform(operation, sources, into: folder, host: context.host, clash: .replace, updates: context.updateNotice)
            },
            Action(id: "filing.keepBoth", title: "Keep Both", subtitle: "The new one gets a number",
                   icon: .symbol("plus.square.on.square"), countsAsPick: false) { [self] context in
                perform(operation, sources, into: folder, host: context.host, clash: .keepBoth, updates: context.updateNotice)
            },
            Action(id: "filing.stop", title: "Stop", icon: .symbol("xmark"), countsAsPick: false) { _ in .keepOpen },
        ]
    }

    static func clashTitle(_ names: [String], folderName: String) -> String {
        names.count == 1 ? "\u{201C}\(names[0])\u{201D} is already in \u{201C}\(folderName)\u{201D}"
                         : "\(names.count) items are already in \u{201C}\(folderName)\u{201D}"
    }

    /// The notice's Undo. It captures the record, not the row: it runs on the original item.
    private func undoAction(_ record: FilingRecord) -> Action {
        let title: String
        switch record.operation {
        case .move: title = "Undo Move"
        case .copy: title = "Undo Copy"
        case .alias: title = "Undo Make Alias"
        }
        return Action(id: FileFiling.undoID, title: title, countsAsPick: false) { [self] context in
            if let failure = context.host.undoFiling(record) {
                // A move goes back to the folder it came from: that is the folder the message is about.
                let folder = record.operation == .move ? record.items.first?.source.deletingLastPathComponent() ?? record.folder
                                                       : record.folder
                return .failed("Couldn\u{2019}t undo: " + FileFiling.message(failure, record.operation, folder))
            }
            if record.operation == .move, let index = index() {
                for item in record.items { index.applyMove(from: item.result, to: item.source) }
            }
            return .keepOpen
        }
    }

    /// A failure notice. A read-only folder offers Show in Finder, to fix it there: the
    /// destination, or for an item a move cannot take out, the folder it is in.
    private func failure(_ failure: FilingFailure, _ operation: FilingOperation, _ folder: URL) -> ActionOutcome {
        let message = FileFiling.message(failure, operation, folder)
        let fixAt: URL
        switch failure {
        case .readOnly: fixAt = folder
        case .unmovable(let stuck): fixAt = stuck.deletingLastPathComponent()
        default: return .failed(message)
        }
        let reveal = Action(id: "filing.revealFolder", title: "Show in Finder", icon: .symbol("folder"),
                            countsAsPick: false) { context in
            context.host.reveal(fixAt)
            return .dismiss
        }
        return .notice(.failure(message, fix: reveal))
    }

    /// A path with links resolved, for telling whether two folders are the same one.
    static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// The spellings an index may know a path by: `canonicalPath`, and the same with a leading
    /// "/private" that Foundation's `resolvingSymlinksInPath` drops again ("/var/…" against the
    /// file index's "/private/var/…"). Without the second, a folder under /private (a temporary
    /// folder) was offered itself, its parent and its contents as destinations.
    static func pathSpellings(_ url: URL) -> [String] {
        let path = canonicalPath(url)
        var out = [path]
        if let resolved = realpath(url.standardizedFileURL.path, nil) {
            let real = String(cString: resolved)
            free(resolved)
            if real != path { out.append(real) }
        }
        return out
    }

    // MARK: Wording and names

    static func successMessage(_ operation: FilingOperation, folderName: String) -> String {
        switch operation {
        case .move: return "Moved to \(folderName)"
        case .copy: return "Copied to \(folderName)"
        case .alias: return "Made an alias in \(folderName)"
        }
    }

    /// The notice while work goes on in the background: 'Copying to Invoices'.
    static func startedMessage(_ operation: FilingOperation, folderName: String) -> String {
        operation == .move ? "Moving to \(folderName)" : "Copying to \(folderName)"
    }

    static func symbol(_ operation: FilingOperation) -> String {
        operation == .move ? "arrow.forward.folder" : "doc.on.doc"
    }

    static func message(_ failure: FilingFailure, _ operation: FilingOperation, _ folder: URL) -> String {
        let folderName = folder.lastPathComponent
        switch failure {
        case .readOnly: return "\(folderName) is read-only"
        case .noSpace: return "Not enough space in \(folderName)"
        case .folderMissing: return "\u{201C}\(folderName)\u{201D} is no longer there"
        case .sourceMissing(let url): return "\u{201C}\(url.lastPathComponent)\u{201D} is no longer there"
        case .unsupported: return "Filing isn\u{2019}t available here"
        case .unmovable(let url):
            return "\u{201C}\(url.deletingLastPathComponent().lastPathComponent)\u{201D} is read-only, so \u{201C}\(url.lastPathComponent)\u{201D} can\u{2019}t be moved out of it"
        case .nameTaken(let name): return "\u{201C}\(name)\u{201D} is already in \(folderName)"
        case .alreadyThere: return "Already in \(folderName)"
        case .sameName(let name): return "Two items are named \u{201C}\(name)\u{201D}"
        case .partial: return "Couldn\u{2019}t finish, and some items are still in \(folderName)"
        case .other:
            switch operation {
            case .move: return "Couldn\u{2019}t move to \(folderName)"
            case .copy: return "Couldn\u{2019}t copy to \(folderName)"
            case .alias: return "Couldn\u{2019}t make an alias in \(folderName)"
            }
        }
    }

    /// The header line of a large copy (or a move to another disk) on its way: 'Copying 3 of 7 · 42%'.
    public static func progressMessage(_ operation: FilingOperation = .copy, item: Int, total: Int, fraction: Double) -> String {
        let percent = Int((min(max(fraction, 0), 1) * 100).rounded())
        let verb = operation == .move ? "Moving" : "Copying"
        return total > 1 ? "\(verb) \(item) of \(total) \u{00B7} \(percent)%" : "\(verb) \u{00B7} \(percent)%"
    }

    /// The name the item takes in the folder: its own, or for an alias Finder's 'Report.pdf alias'.
    static func targetName(_ source: URL, _ operation: FilingOperation) -> String {
        operation == .alias ? source.lastPathComponent + " alias" : source.lastPathComponent
    }

    /// Finder's Keep Both name: 'a.txt' → 'a 2.txt', then 'a 3.txt'; 'Report 2.pdf' → 'Report 3.pdf';
    /// a folder keeps any dot in its name ('My.Project 2'). `isTaken` decides whether a name is
    /// free (a disk that ignores case takes 'A 2.txt' for 'a 2.txt').
    public static func keepBothName(_ name: String, isDirectory: Bool, isTaken: (String) -> Bool) -> String {
        let ns = name as NSString
        let ext = isDirectory ? "" : ns.pathExtension
        var base = ext.isEmpty ? name : ns.deletingPathExtension
        var n = 2
        if let space = base.lastIndex(of: " "), let number = Int(base[base.index(after: space)...]), number >= 2 {
            base = String(base[..<space])
            n = number + 1
        }
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }
}
