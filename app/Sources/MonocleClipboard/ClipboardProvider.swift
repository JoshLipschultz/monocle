import Foundation
import MonocleCore
import ClipboardKit

/// Rows for the clipboard history.
///
/// - Under the keywords "clip" and "clipboard" (not exclusive, so an application whose name
///   starts with the word is still found): with nothing after the keyword the items, pinned
///   ones first and then the most recent first; with a text, the items that contain it. The
///   rows are pinned above what the other providers answer to the same text.
/// - Without a keyword: only the two commands, by the start of their title or of one of its
///   words, from two letters on, and only while there is a history to show or clear.
///
/// The keystroke path reads the kit's in-memory list (one lock, no copy) and a cache of
/// lowercased bytes rebuilt when the list changes. It never touches the disk or the pasteboard.
@MainActor
final class ClipboardProvider: Provider {
    nonisolated static let providerID: ProviderID = "clipboard"
    /// Show Clipboard History and Clear Clipboard History.
    nonisolated static let commandKind: ItemKind = "clipboardCommand"
    nonisolated static let keywordList = [
        ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History"),
        ProviderKeyword(prefix: "clipboard", requiresSpace: true, exclusive: false, title: "Clipboard History"),
    ]
    /// What Show Clipboard History puts in the search field.
    nonisolated static let keywordQuery = "clip "
    nonisolated static let rowLimit = 50

    enum Command: String, CaseIterable {
        case show, clear

        var title: String {
            switch self {
            case .show: return "Show Clipboard History"
            case .clear: return "Clear Clipboard History"
            }
        }
        var symbol: String { self == .show ? "list.clipboard" : "trash" }
        var itemID: ItemID { ItemID(provider: ClipboardProvider.providerID, key: "command." + rawValue) }
    }

    let id = ClipboardProvider.providerID
    var keywords: [ProviderKeyword] { ClipboardProvider.keywordList }
    var status: ProviderStatus { ProviderStatus(itemCount: store.history?.count ?? 0) }

    private let store: ClipboardStore
    private let clock: any MonocleClock
    private let options: @MainActor () -> ClipboardOptions
    private weak var host: (any ProviderHost)?

    /// Lowercased bytes of what a typed text is looked for in, one entry per item of
    /// `itemsPinnedFirst()`, valid for one generation of the history.
    private struct Searchable {
        var item: ClipboardItem
        var title: [UInt8]
        var body: [UInt8]
    }
    private var searchable: [Searchable] = []
    private var searchableGeneration: UInt64?

    init(store: ClipboardStore, clock: any MonocleClock, options: @escaping @MainActor () -> ClipboardOptions) {
        self.store = store
        self.clock = clock
        self.options = options
    }

    func start(host: any ProviderHost) {
        self.host = host
        store.start(options: options())
    }

    func stop() { store.stop() }

    /// The newest copy should be in the list the moment the launcher shows, not at the next
    /// tick (up to three seconds away when nothing was copied for a while). One look at the
    /// change count; the content is read only if it changed. Nothing while the history is off.
    func launcherDidShow() { store.pollNow() }

    func historyDidChange() { host?.indexDidChange(id) }

    // MARK: Query

    func query(_ query: Query, into results: inout [Candidate]) {
        guard let history = store.history else { return }
        if query.keyword != nil {
            if query.text.isEmpty {
                let now = clock.now()
                for (index, item) in history.itemsPinnedFirst().prefix(Self.rowLimit).enumerated() {
                    results.append(Self.candidate(item, score: Self.listScore(order: index), order: index, now: now))
                }
                return
            }
            appendMatches(of: query.text, in: history, into: &results)
        }
        for command in Command.allCases {
            if let row = commandCandidate(command, text: query.text) { results.append(row) }
        }
    }

    func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        if let command = Command.allCases.first(where: { $0.itemID == id }) {
            return isAvailable(command) ? Self.item(command) : nil
        }
        return store.history?.item(id: id.key).map { ClipboardText.item($0, now: clock.now()) }
    }

    /// One row with the score `query` would give it, also for an item beyond the first fifty.
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, let history = store.history else { return nil }
        if let command = Command.allCases.first(where: { $0.itemID == id }) {
            return query.keyword != nil && query.text.isEmpty ? nil : commandCandidate(command, text: query.text)
        }
        guard query.keyword != nil else { return nil }
        refreshSearchable(history)
        guard let order = searchable.firstIndex(where: { $0.item.id == id.key }) else { return nil }
        if query.text.isEmpty {
            return Self.candidate(searchable[order].item, score: Self.listScore(order: order), order: order, now: clock.now())
        }
        let needle = Needle(query.text)
        guard let score = needle.score(searchable[order]) else { return nil }
        return Self.candidate(searchable[order].item, score: score, order: order, now: clock.now())
    }

    // MARK: Items

    /// The score of a row of the unfiltered list. The list is a record of what was copied when,
    /// so its order is carried by the score itself, in steps far larger than anything a ranker
    /// adds for usage: a habit learned under a neighbouring text ("clip inv") must not lift an
    /// old item over newer copies here. (The copy actions do not count as picks on this list
    /// either: see `ClipboardActions`.)
    nonisolated static func listScore(order: Int) -> Int32 {
        Int32(max(0, rowLimit - order)) * 4096
    }

    /// The text typed after one of the keywords ("clip inv" gives "inv", "clip " gives ""), or
    /// nil when the text does not start with a keyword.
    nonisolated static func filterText(in raw: String) -> String? {
        for keyword in keywordList {
            if let rest = QueryRouter.strip(keyword, from: raw) { return rest.trimmingCharacters(in: .whitespacesAndNewlines) }
        }
        return nil
    }

    private static func candidate(_ item: ClipboardItem, score: Int32, order: Int, now: Date) -> Candidate {
        // Earlier in the list (pinned, then newer) is the larger tie-break: 65535 downwards.
        Candidate(item: ClipboardText.item(item, now: now), score: score, pin: PinLevel.answer,
                  tieBreak: TieBreak.value(provider: UInt16(clamping: Int(TieBreak.providerMax) - order)))
    }

    private func refreshSearchable(_ history: ClipboardHistory) {
        let generation = history.generation
        guard generation != searchableGeneration else { return }
        searchable = history.itemsPinnedFirst().map { item in
            var body = item.searchText
            if let app = item.sourceApp { body += "\n" + (app.name ?? app.bundleID) }
            return Searchable(item: item, title: Array(item.title.lowercased().utf8), body: Array(body.lowercased().utf8))
        }
        searchableGeneration = generation
    }

    private func appendMatches(of text: String, in history: ClipboardHistory, into results: inout [Candidate]) {
        refreshSearchable(history)
        let needle = Needle(text)
        // The list is already in the order rows of one score are shown in, so the first fifty
        // of each score are the ones that can make the cut.
        var found: [(score: Int32, order: Int)] = []
        var perScore: [Int32: Int] = [:]
        for (order, entry) in searchable.enumerated() {
            guard let score = needle.score(entry), perScore[score, default: 0] < Self.rowLimit else { continue }
            perScore[score, default: 0] += 1
            found.append((score, order))
        }
        guard !found.isEmpty else { return }
        found.sort { ($0.score, -$0.order) > ($1.score, -$1.order) }
        let now = clock.now()
        for hit in found.prefix(Self.rowLimit) {
            results.append(Self.candidate(searchable[hit.order].item, score: hit.score, order: hit.order, now: now))
        }
    }

    /// A typed text, lowercased, as the whole phrase and as its words.
    private struct Needle {
        let phrase: [UInt8]
        let words: [[UInt8]]
        let length: Int

        init(_ text: String) {
            let lowered = text.lowercased()
            phrase = Array(lowered.utf8)
            words = lowered.split(whereSeparator: \.isWhitespace).map { Array($0.utf8) }
            length = lowered.count
        }

        /// nil when the item does not contain the text. A title that shows the phrase where it
        /// starts, then where a word starts, then anywhere; under all of those an item found only
        /// in the rest of its text (or by the app it was copied from).
        func score(_ entry: Searchable) -> Int32? {
            if let at = Bytes.find(phrase, in: entry.title) {
                if at == 0 { return ScoreScale.prefixMatch(queryLength: length) }
                if !Bytes.isWordByte(entry.title[at - 1]) { return ScoreScale.wordStartMatch(queryLength: length) }
                return ScoreScale.weakMatch(queryLength: length) + 1
            }
            for word in words where Bytes.find(word, in: entry.title) == nil && Bytes.find(word, in: entry.body) == nil {
                return nil
            }
            return ScoreScale.weakMatch(queryLength: length)
        }
    }

    // MARK: Commands

    private func isAvailable(_ command: Command) -> Bool {
        switch command {
        case .show: return store.hasItems
        case .clear: return store.canClear
        }
    }

    nonisolated static func item(_ command: Command) -> Item {
        let subtitle: String
        switch command {
        case .show: subtitle = "Lists what you copied, most recent first"
        case .clear: subtitle = "Deletes every item, pinned ones included"
        }
        return Item(id: command.itemID, kind: commandKind, title: command.title, subtitle: subtitle, icon: .symbol(command.symbol))
    }

    /// The command when the text is the start of its title or of a word of it (two letters or
    /// more), and there is a history for it to act on. Never scattered letters.
    private func commandCandidate(_ command: Command, text: String) -> Candidate? {
        guard text.count >= 2, isAvailable(command) else { return nil }
        let title = Array(command.title.lowercased().utf8), typed = Array(text.lowercased().utf8)
        var from = 0
        while let at = Bytes.find(typed, in: title, from: from) {
            if at == 0 { return Candidate(item: Self.item(command), score: ScoreScale.prefixMatch(queryLength: text.count)) }
            if !Bytes.isWordByte(title[at - 1]) {
                return Candidate(item: Self.item(command), score: ScoreScale.wordStartMatch(queryLength: text.count))
            }
            from = at + 1
        }
        return nil
    }
}

/// Byte search over lowercased UTF-8.
enum Bytes {
    /// The offset of the first occurrence of `needle` at or after `from`, or nil.
    static func find(_ needle: [UInt8], in hay: [UInt8], from: Int = 0) -> Int? {
        guard !needle.isEmpty, from >= 0, hay.count - from >= needle.count else { return nil }
        return hay.withUnsafeBytes { h -> Int? in
            needle.withUnsafeBytes { n -> Int? in
                guard let base = h.baseAddress, let found = memmem(base + from, h.count - from, n.baseAddress, n.count) else { return nil }
                return base.distance(to: UnsafeRawPointer(found))
            }
        }
    }

    /// A letter or digit (any non-ASCII byte counts as a letter), so the byte after it does not start a word.
    static func isWordByte(_ b: UInt8) -> Bool {
        b >= 0x80 || (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
    }
}

extension ClipboardProvider {
    /// The store behind the rows, for the module's own tests.
    var storeForTests: ClipboardStore { store }
}
