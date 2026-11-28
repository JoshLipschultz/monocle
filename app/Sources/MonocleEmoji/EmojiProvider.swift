import Foundation
import MonocleCore
import EmojiKit

/// Emoji and text symbols as result rows.
///
/// **Scope.** Keyword only: ":" (":rocket", exclusive) and "emoji " ("emoji rocket"). The word
/// keyword is not exclusive, so "emoji list" still finds a file of that name and "emoji movie"
/// can still be searched for: under it the emoji are pinned above the other rows
/// (`PinLevel.answer`) and at most `wordKeywordLimit` are listed, leaving room for those.
/// Plain text never shows emoji. The keyword alone (":" or "emoji ") lists the recently used
/// ones, newest first, then the most popular.
///
/// **Matcher.** EmojiKit's own word and prefix matcher over names and keywords, not the
/// app's subsequence engine (see the kit's README for why). Cost per keystroke, from the
/// kit's release measurements on this Mac: 30 to 90 µs for typical queries, 150 to 175 µs
/// for the worst single letter ("e"), under 0.5 ms for the worst case found, 2 µs for a
/// blank query; debug builds are 10 to 20 times slower. This adapter adds one `Item` (one
/// title string) per row, at most 50. No I/O: the kit reads a snapshot under a short lock.
///
/// **Order.** The pipeline sorts by score, then `tieBreak`. The kit's order is kept by
/// giving each row a score no higher than the row before it and a `tieBreak` that falls
/// with the position, so recents stay ahead of popular rows on a blank query and equal
/// scores keep the kit's table order.
///
/// **Rows.** The emoji is the row's icon (`ItemIcon.glyph`, drawn by the icon cache off the
/// keystroke path), the title is its name ("Thumbs up") and the subtitle its category, or
/// "Recently Used" (what Return does is the first row of the Tab list and on the settings page,
/// not repeated on every row). The payload is the string as
/// shown, skin tone applied; the id is the base string, which is stable across table rebuilds.
@MainActor
final class EmojiProvider: Provider {
    static let providerID: ProviderID = "emoji"
    static let kind: ItemKind = "emoji"
    static let limit = 50
    /// Under the word keyword the other providers answer too: the emoji leave them some rows.
    static let wordKeywordLimit = 40

    let id = EmojiProvider.providerID
    let keywords = [
        ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true, title: "Emoji and symbols"),
        ProviderKeyword(prefix: "emoji", requiresSpace: true, exclusive: false, title: "Emoji and symbols"),
    ]

    private let store: EmojiStore
    private weak var host: (any ProviderHost)?

    init(store: EmojiStore) { self.store = store }

    var status: ProviderStatus {
        ProviderStatus(itemCount: store.searcher?.index.entries.count ?? 0, isIndexing: false,
                       message: store.searcher?.persistenceError.map { _ in EmojiSettings.historyProblem })
    }

    func start(host: any ProviderHost) {
        self.host = host
        store.onChange = { [weak self] in
            guard let self else { return }
            self.host?.indexDidChange(self.id)
        }
        store.load()
    }

    func reindex() {
        store.load()
        host?.indexDidChange(id)
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        guard let keyword = query.keyword, let searcher = store.searcher else { return }
        // A keyword that is not exclusive lets every other provider answer the text as typed;
        // the emoji the keyword asked for stay above those.
        let pin = keyword.exclusive ? PinLevel.none : PinLevel.answer
        let rows = searcher.search(query.text, limit: keyword.exclusive ? EmojiProvider.limit : EmojiProvider.wordKeywordLimit)
        guard !rows.isEmpty else { return }
        // Only the bare keyword is labelled: that is where recents lead the list.
        let recents: Set<String> = query.text.isEmpty
            ? Set(searcher.recents(limit: EmojiProvider.limit).map(\.entry.string)) : []
        var ceiling = Int32.max
        results.reserveCapacity(results.count + rows.count)
        for (position, row) in rows.enumerated() {
            ceiling = min(ceiling, Int32(clamping: row.score))
            results.append(Candidate(item: EmojiProvider.item(for: row.entry, shown: row.string,
                                                              recent: recents.contains(row.entry.string)),
                                     score: ceiling, pin: pin, tieBreak: TieBreak.providerMax - Int32(position)))
        }
    }

    func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, let searcher = store.searcher,
              let entry = searcher.index.entry(for: id.key), entry.string == id.key else { return nil }
        return EmojiProvider.item(for: entry, shown: EmojiProvider.shownString(for: entry, in: searcher), recent: false)
    }

    /// A learned pick beyond the first 50 matches comes back with the kit's own score. One
    /// uncut search (the same pass over the kit's buffer; only the result array is longer).
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, query.keyword != nil, !query.text.isEmpty, let searcher = store.searcher else { return nil }
        let rows = searcher.search(query.text, limit: searcher.index.entries.count)
        guard let row = rows.first(where: { $0.entry.string == id.key }) else { return nil }
        return Candidate(item: EmojiProvider.item(for: row.entry, shown: row.string, recent: false),
                         score: Int32(clamping: row.score),
                         pin: query.keyword?.exclusive == false ? PinLevel.answer : PinLevel.none)
    }

    // MARK: Rows

    static func shownString(for entry: EmojiEntry, in searcher: EmojiSearcher) -> String {
        let tone = searcher.skinTone(for: entry)
        return tone == .none ? entry.string : EmojiText.applying(tone, to: entry.string)
    }

    static func item(for entry: EmojiEntry, shown: String, recent: Bool) -> Item {
        Item(id: ItemID(provider: providerID, key: entry.string), kind: kind,
             title: displayName(entry.name),
             subtitle: recent ? "Recently Used" : entry.category.title,
             icon: .glyph(shown),
             payload: .text(shown))
    }

    /// The kit's names are mostly lower case ("thumbs up", "flag of France"): start them
    /// with a capital, as a row title, and leave the rest alone.
    static func displayName(_ name: String) -> String {
        guard let first = name.first, first.isLowercase else { return name }
        return first.uppercased() + name.dropFirst()
    }
}
