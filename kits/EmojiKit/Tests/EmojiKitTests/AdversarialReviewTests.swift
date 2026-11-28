import Foundation
import Synchronization
import Testing
@testable import EmojiKit
@testable import EmojiTableBuilder

// Adversarial review of EmojiKit.
//
// Every test in `AdversarialReviewTests` states the behaviour the brief, the
// README or the kit's own doc comments promise, and FAILED against the kit as
// reviewed. All of them pass since the fixes (see ReviewFixTests.swift for the
// tests added with those fixes); they are kept unchanged as regression tests,
// apart from one print string in the measurements that said search waits on
// the save lock, which is no longer true. Tests that would trap run as exit tests, so one crash does not
// take the rest of `swift test` down with it.
//
// `AdversarialReviewMeasurements` asserts nothing; it prints numbers the
// README's cost table leaves out.

/// Storage that holds good data but whose first `failingLoads` reads throw,
/// as a file can when it is briefly unreadable.
private final class FlakyStorage: EmojiStorage {
    struct Busy: Error {}
    private let data: Mutex<Data?>
    private let failingLoads: Mutex<Int>
    init(_ initial: Data?, failingLoads: Int) {
        data = Mutex(initial)
        self.failingLoads = Mutex(failingLoads)
    }
    func load() throws -> Data? {
        let fail = failingLoads.withLock { n -> Bool in
            if n > 0 { n -= 1; return true }
            return false
        }
        if fail { throw Busy() }
        return data.withLock { $0 }
    }
    func save(_ newValue: Data) throws { data.withLock { $0 = newValue } }
    var current: Data? { data.withLock { $0 } }
}

@Suite struct AdversarialReviewTests {
    let clock = FakeClock()
    let index = EmojiIndex.bundled

    func make(_ storage: any EmojiStorage = InMemoryEmojiStorage()) -> EmojiSearcher {
        EmojiSearcher(storage: storage, clock: clock)
    }

    /// The strings of the best `limit` matches, computed outside `#expect` so a
    /// failure prints the result and not the whole index.
    func top(_ query: String, _ limit: Int) -> [String] { index.top(query, limit) }

    // MARK: 1. Traps

    /// `EmojiSearcher.search` is the per-keystroke call. Its own tests promise
    /// that a negative limit gives no results (`search("heart", limit: -3)`),
    /// but with any history a blank query reaches `.prefix(limit)` with the
    /// negative value and the process dies.
    @Test func blankQueryWithNegativeLimitAndHistoryDoesNotTrap() async {
        await #expect(processExitsWith: .success) {
            let s = EmojiSearcher(storage: InMemoryEmojiStorage(), clock: FakeClock())
            s.recordUse(of: "🚀")
            precondition(s.search("heart", limit: -1).isEmpty) // fine: non-blank query
            _ = s.search("", limit: -1)                        // traps
        }
    }

    /// README: out-of-range values in an otherwise valid file are dropped.
    /// A finite but huge `score` passes the load filter and then goes through
    /// `Int(score.rounded())` in `frequentlyUsed`.
    @Test func hugeStoredScoreDoesNotTrapFrequentlyUsed() async {
        await #expect(processExitsWith: .success) {
            let json = #"{"version":1,"defaultSkinTone":0,"skinTones":{},"usage":{"🚀":{"count":1,"score":1e300,"last":799999999}}}"#
            let s = EmojiSearcher(storage: InMemoryEmojiStorage(Data(json.utf8)), clock: FakeClock())
            _ = s.search("rocket")   // fine
            _ = s.frequentlyUsed()   // traps
        }
    }

    /// A stored `count` of Int.max is accepted on load; the next pick of that
    /// emoji overflows `usage.count += 1`. The file is not rewritten before
    /// the trap, so every later launch crashes on the same pick.
    @Test func storedCountAtIntMaxDoesNotTrapRecordUse() async {
        await #expect(processExitsWith: .success) {
            let json = #"{"version":1,"defaultSkinTone":0,"skinTones":{},"usage":{"🚀":{"count":9223372036854775807,"score":1,"last":799999999}}}"#
            let s = EmojiSearcher(storage: InMemoryEmojiStorage(Data(json.utf8)), clock: FakeClock())
            s.recordUse(of: "🚀")    // traps
        }
    }

    // MARK: 2. Missing emoji

    /// The twelve hair-style emoji (red, curly, white, no hair for woman, man
    /// and person) are in the system list and in AppleName.strings ("woman
    /// with red hair"), but `emojimeta.dat` links them to 👩 / 👨 / 🧑 as
    /// variants, and the builder keeps only records without a base link.
    /// They are not in the table, cannot be found by any query, cannot be
    /// recorded, and the README's "left out on purpose" list does not
    /// mention them.
    @Test func hairStyleEmojiAreInTheTable() {
        let hair = ["👩‍🦰", "👩‍🦱", "👩‍🦳", "👩‍🦲", "👨‍🦰", "👨‍🦱", "👨‍🦳", "👨‍🦲", "🧑‍🦰", "🧑‍🦱", "🧑‍🦳", "🧑‍🦲"]
        let missing = hair.filter { index.entry(for: $0) == nil }
        #expect(missing.isEmpty, "not in the table: \(missing.joined(separator: " "))")
        let redHair = top("woman with red hair", 5), bald = top("bald", 10), curly = top("curly hair", 10)
        #expect(redHair.contains("👩‍🦰"), "\"woman with red hair\" finds \(redHair)")
        #expect(bald.contains("👨‍🦲"), "\"bald\" finds \(bald)")
        #expect(curly.contains("👩‍🦱"), "\"curly hair\" finds \(curly)")
        let recorded = make().recordUse(of: "👩🏽‍🦰")
        #expect(recorded, "recordUse(of: \"👩🏽‍🦰\") returned false")
    }

    // MARK: 3. Persistence: history destroyed

    static let goodFile = #"{"version":1,"defaultSkinTone":3,"skinTones":{"👋":5},"usage":{"🚀":{"count":4,"score":3,"last":799999990},"🍕":{"count":2,"score":2,"last":799999980}}}"#

    /// One failed read (the data itself is intact) is treated like a corrupt
    /// file: the searcher starts empty and the next pick overwrites the good
    /// file. History, the default tone and the per-emoji tones are all gone.
    @Test func oneFailedReadDoesNotDestroyTheStoredHistory() {
        let storage = FlakyStorage(Data(Self.goodFile.utf8), failingLoads: 1)
        let first = make(storage)
        #expect(first.persistenceError != nil) // reported, good
        first.recordUse(of: "👍")              // one pick later...

        let second = make(storage)             // ...the next launch reads the file fine
        #expect(second.recents().map(\.entry.string).contains("🚀"), "recents after relaunch: \(second.recents().map(\.string))")
        #expect(second.defaultSkinTone == .medium)
        #expect(second.search("waving hand").first?.string == "👋🏿")
    }

    /// The same with the real `FileEmojiStorage` in a temporary directory: the
    /// usage file is made unreadable (mode 000) for one launch, as a
    /// permissions or sync hiccup would. The pick in that launch replaces it
    /// (an atomic write only needs the directory), so the history is gone
    /// after the mode is restored.
    @Test func anUnreadableUsageFileIsNotReplaced() throws {
        try withTemporaryDirectory { dir in
            let storage = FileEmojiStorage(directory: dir)
            try storage.save(Data(Self.goodFile.utf8))
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storage.fileURL.path)

            let first = make(storage)
            let reported = first.persistenceError
            #expect(reported != nil)
            first.recordUse(of: "👍")

            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: storage.fileURL.path)
            let after = make(storage).recents().map(\.entry.string)
            #expect(after.contains("🚀") && after.contains("🍕"), "recents after the file became readable again: \(after)")
        }
    }

    /// A file written by a newer build (version 2) is not understood, which is
    /// fine, but it is then silently replaced by a version-1 file on the next
    /// pick. Running an older build once wipes the newer build's data.
    @Test func aNewerVersionFileIsNotOverwritten() {
        let v2 = #"{"version":2,"defaultSkinTone":3,"skinTones":{},"usage":{"🚀":{"count":4,"score":3,"last":799999990}},"somethingNew":true}"#
        let storage = FlakyStorage(Data(v2.utf8), failingLoads: 0)
        let s = make(storage)
        #expect(s.persistenceError != nil)
        s.recordUse(of: "👍")
        #expect(storage.current == Data(v2.utf8), "the version-2 file was replaced by: \(String(decoding: storage.current ?? Data(), as: UTF8.self))")
    }

    /// `Stored` declares defaults for every field, but synthesized `Decodable`
    /// ignores them: a version-1 file lacking `skinTones` or `defaultSkinTone`
    /// is rejected whole, and then overwritten.
    @Test func aVersionOneFileWithoutTheOptionalKeysStillLoads() {
        let json = #"{"version":1,"usage":{"🚀":{"count":4,"score":3,"last":799999990}}}"#
        let s = make(InMemoryEmojiStorage(Data(json.utf8)))
        #expect(s.persistenceError == nil, "\(s.persistenceError ?? "")")
        #expect(s.recents().map(\.string) == ["🚀"])
    }

    // MARK: 4. Recents

    /// Two keys in the usage file that name the same entry ("👍" and "👍🏽",
    /// or "☺" and "☺️" after the table changes which spelling it lists) give
    /// the same row twice. The README promises history survives a
    /// regenerated table.
    @Test func twoUsageKeysForOneEntryGiveOneRow() {
        let json = #"{"version":1,"defaultSkinTone":0,"skinTones":{},"usage":{"👍":{"count":1,"score":1,"last":799999999},"👍🏽":{"count":1,"score":1,"last":799999998},"☺":{"count":1,"score":1,"last":799999997},"☺️":{"count":1,"score":1,"last":799999996}}}"#
        let s = make(InMemoryEmojiStorage(Data(json.utf8)))
        #expect(s.persistenceError == nil)
        #expect(s.recents().map(\.string) == ["👍", "☺️"])
        #expect(s.frequentlyUsed().map(\.string).sorted() == ["☺️", "👍"])
        let blank = s.search("", limit: 6).map(\.string)
        #expect(Set(blank).count == blank.count, "empty query rows: \(blank)")
    }

    /// Recents are ordered by wall-clock timestamp alone. If the clock steps
    /// back a few seconds between two picks (a time sync), the newest pick
    /// sorts behind the older one. The kit's own backwards-clock test compares
    /// a Set, so it cannot see this.
    @Test func theNewestPickIsFirstEvenIfTheClockSteppedBack() {
        let s = make()
        s.recordUse(of: "🚀")
        clock.advance(-5)
        s.recordUse(of: "🍕")
        #expect(s.recents().map(\.string) == ["🍕", "🚀"])
        #expect(s.search("", limit: 1).map(\.string) == ["🍕"])
    }

    /// A `last` far in the future is finite, so it is kept, and `recordUse`
    /// never lowers it: that entry stays at the top of recents for ever.
    @Test func aFutureDatedEntryDoesNotPinRecents() {
        let json = #"{"version":1,"defaultSkinTone":0,"skinTones":{},"usage":{"🚀":{"count":1,"score":1,"last":1e18}}}"#
        let s = make(InMemoryEmojiStorage(Data(json.utf8)))
        s.recordUse(of: "🍕")
        clock.advance(days: 400)
        s.recordUse(of: "🦊")
        #expect(s.recents().first?.string == "🦊", "recents: \(s.recents().map(\.string))")
    }

    /// The 300-entry cap evicts by faded score with no regard for which entry
    /// was just picked. Once 300 emoji have each been used twice, a first pick
    /// of anything else returns true and is thrown away at once.
    @Test func aPickIsNeverEvictedByTheCapItTriggers() {
        let s = make()
        for e in index.entries.prefix(EmojiSearcher.maxRememberedEntries) {
            s.recordUse(of: e.string)
            s.recordUse(of: e.string)
        }
        clock.advance(3600)
        let fresh = index.entries[1000].string
        #expect(s.recordUse(of: fresh))
        #expect(s.recents(limit: 1).map(\.entry.string) == [fresh], "newest recent is \(s.recents(limit: 1).map(\.string)), not \(fresh)")
    }

    /// `recordUse` documents "returns false, and records nothing, if the
    /// string is not in the table". Strings of two grapheme clusters, and a
    /// tone modifier stuck on a key glyph, are accepted, and the stray
    /// modifier is stored as the user's tone choice.
    @Test func recordUseRejectsStringsThatAreNotOneListedEmoji() throws {
        for junk in ["🏽👍", "\u{FE0F}👍", "⌘🏽", "🇫🇷🏽"] {
            let accepted = make().recordUse(of: junk)
            #expect(!accepted, "accepted \(junk.unicodeScalars.map { String($0.value, radix: 16) }) (\(junk.count) grapheme clusters)")
        }
        let s = make()
        s.recordUse(of: "🏽👍")
        let thumbs = try #require(index.entry(for: "👍"))
        let tone = s.skinTone(for: thumbs)
        #expect(tone == .none, "a stray modifier before the emoji set its tone to \(tone)")
    }

    // MARK: 5. Search

    /// `EmojiSearcher` and `EmojiIndex` disagree about what an empty query is.
    /// A query with no letters that is not ASCII (a non-breaking space, which
    /// is what Option-Space types and Option-Space is the launcher's hotkey;
    /// an ideographic space; a full-width colon) gets the popular list
    /// without the recents that "" and " " get.
    @Test func blankLookingQueriesShowRecentsLikeTheEmptyQuery() {
        let s = make()
        s.recordUse(of: "🦊"); clock.advance(1)
        s.recordUse(of: "—")
        let empty = s.search("", limit: 4).map(\.string)
        #expect(Array(empty.prefix(2)) == ["—", "🦊"])
        for q in ["\u{00A0}", " \u{00A0}", "\u{3000}", "：", "\u{2009}"] {
            #expect(s.search(q, limit: 4).map(\.string) == empty, "query \(q.unicodeScalars.map { "U+" + String($0.value, radix: 16) })")
        }
    }

    /// A query that has content, but no searchable letters and no table entry,
    /// is answered as if nothing had been typed: the most popular emoji.
    /// README: "Usage and popularity only reorder matches: they never add an
    /// entry the text does not match."
    @Test func aQueryThatMatchesNothingReturnsNothing() {
        let popular = top("", 5)
        for q in ["∰", "→→", "👍👍", "🫱🏻‍🫲🏿", "👩🏽‍🤝‍👨🏿", "👨\u{200D}", "🇫"] {
            let got = top(q, 5)
            #expect(got != popular, "query \(q) returns the popular list \(got)")
        }
    }

    /// Apple's names spell "and" as "&", the fold drops "&", and the builder
    /// removes "and" from keywords as a stop word. Since every query word must
    /// match, typing a country's ordinary name finds nothing, and the row
    /// that was there for "trinidad" vanishes as soon as " and" is typed.
    @Test func andInANameStillFindsTheEntry() {
        let expected: [(String, String)] = [
            ("trinidad", "🇹🇹"), ("trinidad and", "🇹🇹"), ("trinidad and tobago", "🇹🇹"),
            ("bosnia and herzegovina", "🇧🇦"), ("antigua and barbuda", "🇦🇬"), ("sao tome and principe", "🇸🇹"),
        ]
        for (query, flag) in expected {
            let got = top(query, 3)
            #expect(got.first == flag, "\"\(query)\" finds \(got)")
        }
    }

    // MARK: 6. Table format

    /// `EmojiTable.parse` is public "for custom tables". A table saved with
    /// CRLF line endings yields nothing, because "\r\n" is one Character and
    /// never equals the "\n" separator.
    @Test func aTableWithCRLFLineEndingsParses() {
        let parsed = EmojiTable.parse("A\ts\t0\t0\talpha\r\nB\ts\t0\t0\tbeta\r\n")
        #expect(parsed.entries.map(\.name) == ["alpha", "beta"], "issues: \(parsed.issues)")
    }

    /// `render` is documented as the inverse of `parse`, but an entry whose
    /// string is "#" (a plausible text symbol) is written as a line that
    /// `parse` reads as metadata and drops without an issue.
    @Test func anEntryWhoseStringIsANumberSignRoundTrips() {
        let entry = EmojiEntry(string: "#", name: "number sign", category: .punctuation)
        let parsed = EmojiTable.parse(EmojiTable.render(entries: [entry], metadata: []))
        #expect(parsed.entries.map(\.string) == ["#"], "issues: \(parsed.issues)")
    }

    // MARK: 7. Unicode-only fallback

    /// The fallback builds flags from every two-letter ISO region Foundation
    /// can name. That includes regions that are not emoji flags (EZ, the
    /// Eurozone; QO, Outlying Oceania), which draw as two boxed letters.
    @Test func fallbackFlagsAreAllRealFlags() {
        let fallback = EmojiTableBuilder.build(source: EmptyEmojiSource(), osDescription: "test")
        let fallbackFlags = Set(fallback.entries.filter { $0.category == .flags && $0.string.unicodeScalars.count == 2 }.map(\.string))
        let systemFlags = Set(index.entries(in: .flags).map(\.string))
        let bogus = fallbackFlags.subtracting(systemFlags).sorted()
        #expect(bogus.isEmpty, "fallback flags the system does not list: \(bogus) \(bogus.compactMap { index.entry(for: $0)?.name })")
    }
}

/// Numbers only; nothing here fails.
@Suite(.serialized) struct AdversarialReviewMeasurements {
    static var configuration: String {
        #if DEBUG
        "debug"
        #else
        "release"
        #endif
    }

    @Test func costsTheReadmeLeavesOut() throws {
        let index = EmojiIndex.bundled
        var buffer: [EmojiIndex.Match] = []
        func median(_ n: Int, _ body: () -> Void) -> Double { BenchmarkTests.measure(n, body).median }
        func line(_ s: String) { print("[EmojiKit review \(Self.configuration)] \(s)") }

        // README: one-letter query 30 to 34 µs ("h"); worst case found 255 µs ("a b c d e f g h").
        for q in ["h", "e", "a", "e e e e e e e e", "a a a a a a a a"] {
            line(String(format: "query \"%@\": median %.1f µs", q, median(200) { index.search(q, limit: 50, into: &buffer) }))
        }
        // README: "Only the first 96 bytes ... of a query are used". The non-ASCII
        // path folds the whole string first.
        for n in [10_000, 1_000_000] {
            let accented = String(repeating: "é", count: n)
            let ascii = String(repeating: "a", count: n)
            line(String(format: "pasted query of %d characters: non-ASCII %.2f ms, ASCII %.2f ms", n,
                        median(5) { index.search(accented, limit: 50, into: &buffer) } / 1000,
                        median(5) { index.search(ascii, limit: 50, into: &buffer) } / 1000))
        }
        // README: empty query through the searcher 3 µs, recordUse 10 µs (both with 5 entries of history).
        let clock = FakeClock()
        let memory = EmojiSearcher(storage: InMemoryEmojiStorage(), clock: clock)
        for e in index.entries.prefix(300) { memory.recordUse(of: e.string); clock.advance(1) }
        line(String(format: "300 entries of history: empty query %.1f µs, recordUse (in memory) %.1f µs",
                    median(200) { _ = memory.search("", limit: 50) }, median(100) { memory.recordUse(of: "🚀") }))
        try withTemporaryDirectory { dir in
            let file = EmojiSearcher(storage: FileEmojiStorage(directory: dir), clock: clock)
            for e in index.entries.prefix(300) { file.recordUse(of: e.string); clock.advance(1) }
            let t = BenchmarkTests.measure(200) { file.recordUse(of: "🚀") }
            line(String(format: "300 entries of history: recordUse (FileEmojiStorage, temp dir) median %.1f µs, worst %.1f µs", t.median, t.worst))
        }
    }
}
