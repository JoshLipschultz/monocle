import Foundation
import Synchronization
import Testing
@testable import EmojiKit
@testable import EmojiTableBuilder

// Tests added while fixing the adversarial review's findings. They pin the
// behaviour chosen for each fix beyond what the reviewer's own tests check.

/// Storage that counts saves, and can refuse to load.
private final class CountingStorage: EmojiStorage {
    struct Unreadable: Error {}
    private let box: Mutex<(data: Data?, saves: Int)>
    let loadFails: Bool
    init(_ data: Data? = nil, loadFails: Bool = false) {
        box = Mutex((data, 0))
        self.loadFails = loadFails
    }
    func load() throws -> Data? {
        if loadFails { throw Unreadable() }
        return box.withLock { $0.data }
    }
    func save(_ data: Data) throws { box.withLock { $0.data = data; $0.saves += 1 } }
    var saves: Int { box.withLock { $0.saves } }
    var data: Data? { box.withLock { $0.data } }
}

@Suite struct ReviewFixSearchTests {
    let index = EmojiIndex.bundled

    static let small = EmojiIndex(entries: [
        EmojiEntry(string: "A", name: "salt & pepper", category: .objects),
        EmojiEntry(string: "B", name: "salt", category: .objects),
        EmojiEntry(string: "C", name: "pepper", category: .objects, keywords: ["hot"]),
        EmojiEntry(string: "D", name: "the end", category: .objects),
        EmojiEntry(string: "#", name: "number sign", category: .punctuation),
        EmojiEntry(string: "→", name: "right arrow", category: .arrows),
    ])

    @Test func ampersandInANameIsSearchedAsAnd() {
        let i = Self.small
        #expect(i.top("salt and pepper") == ["A"])
        #expect(i.top("salt & pepper") == ["A"])
        #expect(i.top("salt and").first == "A")
        // The filler word did not remove the plain "salt" row.
        #expect(Set(i.top("salt and")) == ["A", "B"])
        #expect(Set(i.top("salt an")) == ["A", "B"]) // half-typed "and": "an" is a filler word too
        #expect(Set(i.top("salt pe")) == ["A"])
    }

    @Test func fillerWordsNeverRemoveARowButOtherWordsDo() {
        let i = Self.small
        // Optional beside another word, whether or not it matches.
        #expect(Set(i.top("salt")) == ["A", "B"])
        #expect(Set(i.top("salt the")) == ["A", "B"])
        #expect(Set(i.top("of salt with")) == ["A", "B"])
        #expect(i.top("pepper and salt") == ["A"])
        // A real word that matches nothing still empties the list.
        #expect(i.top("salt zzz").isEmpty)
        #expect(i.top("and zzz").isEmpty)
        // A query of filler words alone is matched like any other.
        #expect(i.top("the") == ["D"])
        #expect(i.top("and") == ["A"])
        #expect(i.top("the and").isEmpty)
        #expect(i.top("of").isEmpty)
    }

    @Test func fillerWordsOnTheBundledTable() {
        #expect(index.first("heart and") == "❤️")
        #expect(index.first("heart") == "❤️")
        #expect(index.first("flag of france") == "🇫🇷")
        #expect(index.first("st lucia") == "🇱🇨")
        #expect(index.first("saint lucia") == "🇱🇨")
        #expect(index.first("turks and caicos") == "🇹🇨")
        // "a" alone is still a real query: every hit has a word starting with it.
        for m in index.search("a", limit: 30) {
            let e = index.entries[m.index]
            #expect((EmojiFold.words(of: e.name) + e.keywords).contains { $0.hasPrefix("a") }, "\(e.name)")
        }
    }

    @Test func blankPredicate() {
        let blank = ["", " ", "\t\n", ":", "::", "_", "-", "'", "...", "\u{0}", "\u{7F}", "\u{00A0}", "\u{3000}", "\u{2009}",
                     "\u{200D}", "\u{FE0F}", "\u{FEFF}", "\u{202E}", "\u{E0067}\u{E007F}", "：", "「」", "—", "¿"]
        for q in blank { #expect(EmojiFold.isBlank(q.unicodeScalars), "\(q.unicodeScalars.map { String($0.value, radix: 16) })") }
        let content = ["a", "Z", "7", "é", "日", "$", "+", "<", "=", ">", "^", "`", "|", "~", "∰", "→", "👍", "🏽", "\u{1F1EB}",
                       "\u{FFFD}", "\u{FFFF}", "\u{E000}", " a ", "::x"]
        for q in content { #expect(!EmojiFold.isBlank(q.unicodeScalars), "\(q.unicodeScalars.map { String($0.value, radix: 16) })") }
    }

    @Test func queriesWithoutLetters() {
        let popular = index.top("", 5)
        #expect(popular.count == 5)
        // Blank: the popular list.
        for q in [" ", ":", "::", "\u{00A0}", "\u{200D}", "\u{FE0F}", "：", "...", "\u{0}"] {
            #expect(index.top(q, 5) == popular, "\(q.unicodeScalars.map { String($0.value, radix: 16) })")
        }
        // A listed symbol or emoji finds itself, punctuation included.
        #expect(index.top("$") == ["$"])
        #expect(index.top(" $ ") == ["$"])
        #expect(index.top("—") == ["—"])
        #expect(index.top("→") == ["→"])
        #expect(index.top("👍🏽") == ["👍"])
        // Several: each listed one, once, in order, within the limit.
        #expect(index.top("→→") == ["→"])
        #expect(index.top("👍👍 🚀") == ["👍", "🚀"])
        #expect(index.top("🚀👍🏿❤️", 2) == ["🚀", "👍"])
        #expect(index.top("🚀 ∰ 👍") == ["🚀", "👍"])
        // Content with nothing listed in it: nothing.
        for q in ["∰", "+", "~", "<=>", "🏽", "\u{1F1EB}", "👨\u{200D}", "🫱🏻‍🫲🏿", "\u{FFFD}", "\u{E000}"] {
            #expect(index.top(q).isEmpty, "\(q.unicodeScalars.map { String($0.value, radix: 16) })")
        }
        // In a custom table an ASCII punctuation entry is found, not treated as blank.
        #expect(Self.small.top("#") == ["#"])
        #expect(Self.small.top("##") == Self.small.top("")) // blank: the popular list
        for limit in [-1, 0] {
            for q in ["", "$", "→→", "∰", "👍"] { #expect(index.search(q, limit: limit).isEmpty) }
        }
    }

    @Test func onlyTheStartOfAHugeQueryIsUsed() {
        let heart = index.top("heart", 5)
        #expect(index.top("heart" + String(repeating: " ", count: 20_000) + "zzzzqq", 5) == heart)
        #expect(index.top("heart " + String(repeating: "👍🏽", count: 50_000), 5) == heart)
        // The same answer as the 256-scalar prefix, however long the rest is.
        let accented = String(repeating: "é", count: 1_000_000)
        #expect(index.search(accented) == index.search(String(accented.unicodeScalars.prefix(256))))
        // A cut that lands inside a ZWJ sequence or between a base and its modifier is harmless.
        for pad in 250...258 {
            let q = String(repeating: " ", count: pad) + "👩🏽‍🚀👨‍👩‍👧‍👦"
            #expect(index.search(q, limit: 5).count <= 5)
        }
        let clock = ContinuousClock()
        let took = clock.measure { for _ in 0..<20 { _ = index.search(accented, limit: 50) } }
        print("[EmojiKit bench] 1,000,000-character non-ASCII query: \(took / 20) per search")
        #expect(took < .seconds(2))
    }
}

@Suite struct ReviewFixTableTests {
    @Test func lineEndingsAndNumberSigns() {
        let text = "#format=1\r\n#a comment without equals\r\n\r\n😀\tp\t0\t5\tgrinning face\tgrin\r\nbad line\r\n#\tu\t0\t0\tnumber sign\r\n#️⃣\ts\t0\t0\tkeycap number sign\r\n"
        let parsed = EmojiTable.parse(text)
        #expect(parsed.entries.map(\.string) == ["😀", "#", "#️⃣"])
        #expect(parsed.entries[0].keywords == ["grin"])
        #expect(parsed.metadata == ["format": "1"])
        #expect(parsed.issues.map(\.line) == [5])
        // Mixed endings, and old Mac line endings, also split.
        #expect(EmojiTable.parse("A\ts\t0\t0\talpha\nB\ts\t0\t0\tbeta\r\nC\ts\t0\t0\tgamma\rD\ts\t0\t0\tdelta").entries.map(\.name)
                == ["alpha", "beta", "gamma", "delta"])
        // render -> parse keeps a "#" entry next to real metadata.
        let entries = [EmojiEntry(string: "#", name: "number sign", category: .punctuation, keywords: ["hash"]),
                       EmojiEntry(string: "$", name: "dollar sign", category: .currency)]
        let round = EmojiTable.parse(EmojiTable.render(entries: entries, metadata: [("format", "1")]))
        #expect(round.entries == entries)
        #expect(round.metadata == ["format": "1"])
        #expect(round.issues.isEmpty)
    }
}

@Suite struct ReviewFixSearcherTests {
    let clock = FakeClock()
    let index = EmojiIndex.bundled

    func make(_ storage: any EmojiStorage = InMemoryEmojiStorage()) -> EmojiSearcher {
        EmojiSearcher(storage: storage, clock: clock)
    }

    static let good = #"{"version":1,"defaultSkinTone":3,"skinTones":{"👋":5},"usage":{"🚀":{"count":4,"score":3,"last":799999990},"🍕":{"count":2,"score":2,"last":799999980}}}"#

    // MARK: What happens to the file

    @Test func afterAFailedReadNothingIsSavedInThatRun() {
        let storage = CountingStorage(Data(Self.good.utf8), loadFails: true)
        let s = make(storage)
        #expect(s.persistenceError?.contains("not saved") == true)
        #expect(s.recordUse(of: "👍"))
        s.setDefaultSkinTone(.dark)
        s.forgetUse(of: "👍")
        s.clearHistory()
        s.recordUse(of: "🦊")
        // Memory works for the run; the file was never written.
        #expect(s.recents().map(\.string) == ["🦊"])
        #expect(s.defaultSkinTone == .dark)
        #expect(storage.saves == 0)
        #expect(storage.data == Data(Self.good.utf8))
        #expect(s.persistenceError?.contains("not saved") == true)
    }

    @Test func aNewerVersionFileIsLeftAloneAndReported() {
        for v in [2, 3, 1_000_000] {
            let json = #"{"version":\#(v),"usage":{"🚀":{"count":4,"score":3,"last":799999990}}}"#
            let storage = CountingStorage(Data(json.utf8))
            let s = make(storage)
            #expect(s.persistenceError?.contains("version \(v)") == true)
            #expect(s.recents().isEmpty) // not understood, so not used
            s.recordUse(of: "👍")
            s.setDefaultSkinTone(.light)
            #expect(storage.saves == 0)
            #expect(storage.data == Data(json.utf8))
            #expect(s.recents().map(\.string) == ["👍🏻"])
        }
    }

    @Test func anUnusableButReadableFileIsReplacedOnTheNextSave() {
        for bad in ["", "not json", "[]", #"{"version":0}"#, #"{"version":1,"usage":[]}"#, #"{"version":1,"usage":{"👍":{"seq":-1}}}"#] {
            let storage = CountingStorage(Data(bad.utf8))
            let s = make(storage)
            #expect(s.persistenceError?.contains("replaced") == true, "\(bad)")
            s.recordUse(of: "🚀")
            #expect(s.persistenceError == nil)
            #expect(storage.saves == 1)
            #expect(make(storage).recents().map(\.string) == ["🚀"])
        }
    }

    @Test func everyKeyOfTheFileIsOptional() {
        let cases: [(String, [String], EmojiSkinTone)] = [
            ("{}", [], .none),
            (#"{"version":1}"#, [], .none),
            (#"{"defaultSkinTone":2}"#, [], .mediumLight),
            (#"{"usage":{"🚀":{}}}"#, ["🚀"], .none),
            (#"{"usage":{"🚀":{"last":5},"🍕":{"last":9,"count":3}},"somethingElse":[1,2]}"#, ["🍕", "🚀"], .none),
        ]
        for (json, recents, tone) in cases {
            let s = make(InMemoryEmojiStorage(Data(json.utf8)))
            #expect(s.persistenceError == nil, "\(json): \(s.persistenceError ?? "")")
            #expect(s.recents().map(\.string) == recents, "\(json)")
            #expect(s.defaultSkinTone == tone, "\(json)")
        }
    }

    @Test func savedFilesStayVersionOneAndReadableByTheOldLayout() throws {
        let storage = CountingStorage()
        let s = make(storage)
        s.recordUse(of: "👍🏽")
        let data = try #require(storage.data)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == 1)
        #expect(Set(object.keys) == ["version", "defaultSkinTone", "skinTones", "usage"])
        let usage = try #require((object["usage"] as? [String: [String: Any]])?["👍"])
        #expect(Set(usage.keys) == ["count", "score", "last", "seq"])
        #expect(usage["count"] as? Int == 1)
    }

    // MARK: Values that used to trap or pin

    @Test func extremeStoredValuesAreClampedOrDropped() {
        let json = #"""
        {"version":1,"defaultSkinTone":255,"skinTones":{"👍":200,"👋🏽":4,"nothing":3},
         "usage":{"🚀":{"count":9223372036854775807,"score":1e300,"last":799999999,"seq":18446744073709551615},
                  "🍕":{"count":-9223372036854775808,"score":1e-300,"last":-1e300,"seq":0},
                  "🦊":{"count":1,"score":1,"last":1e18},
                  "🐶":{"count":1,"score":-1,"last":1},
                  "not an emoji":{"count":1,"score":5,"last":1}}}
        """#
        let storage = InMemoryEmojiStorage(Data(json.utf8))
        let s = make(storage)
        #expect(s.persistenceError == nil, "\(s.persistenceError ?? "")")
        #expect(s.defaultSkinTone == .none)
        // The key written with a tone is merged onto its entry.
        #expect(s.search("waving hand").first?.string == "👋🏾")
        #expect(Set(s.recents().map(\.string)) == ["🚀", "🍕", "🦊"]) // negative score dropped
        #expect(s.recents().first?.string == "🚀")                     // highest stored pick order
        #expect(s.frequentlyUsed().first?.string == "🚀")
        #expect(s.frequentlyUsed().allSatisfy { $0.score >= 0 && $0.score <= 1_000_000 })
        for limit in [-1, 0, 1, Int.max] {
            _ = s.search("", limit: limit); _ = s.search("rocket", limit: limit)
            _ = s.recents(limit: limit); _ = s.frequentlyUsed(limit: limit)
        }
        for _ in 0..<3 { for e in ["🚀", "🍕", "🦊"] { #expect(s.recordUse(of: e)) } }
        #expect(s.recents().map(\.string) == ["🦊", "🍕", "🚀"])
        // And it all survives a save and reload.
        let again = make(storage)
        #expect(again.persistenceError == nil)
        #expect(again.recents().map(\.string) == ["🦊", "🍕", "🚀"])
        clock.advance(days: 4000)
        #expect(again.frequentlyUsed().count == 3)
        #expect(again.recordUse(of: "🚀"))
    }

    @Test func aFileWithMoreThanTheCapIsTrimmedOnLoad() {
        var usage: [String] = []
        for (n, e) in index.entries.prefix(500).enumerated() {
            usage.append(#""\#(e.string)":{"count":1,"score":1,"last":\#(700_000_000 + n)}"#)
        }
        let s = make(InMemoryEmojiStorage(Data(#"{"version":1,"usage":{\#(usage.joined(separator: ","))}}"#.utf8)))
        #expect(s.persistenceError == nil)
        let recents = s.recents(limit: 1000).map(\.entry.string)
        #expect(recents.count == EmojiSearcher.maxRememberedEntries)
        #expect(recents.first == index.entries[499].string) // the newest were kept
        #expect(!recents.contains(index.entries[0].string))
    }

    // MARK: Recents

    @Test func pickOrderSurvivesASaveEvenIfTheClockWentBack() {
        let storage = InMemoryEmojiStorage()
        let s = make(storage)
        s.recordUse(of: "🚀")
        clock.advance(-3600)
        s.recordUse(of: "🍕")
        clock.advance(-3600)
        s.recordUse(of: "🦊")
        #expect(s.recents().map(\.string) == ["🦊", "🍕", "🚀"])
        #expect(make(storage).recents().map(\.string) == ["🦊", "🍕", "🚀"])
        // A file from before pick order was stored orders by time.
        let legacy = #"{"version":1,"defaultSkinTone":0,"skinTones":{},"usage":{"🚀":{"count":1,"score":1,"last":10},"🍕":{"count":1,"score":1,"last":30},"🦊":{"count":1,"score":1,"last":20}}}"#
        #expect(make(InMemoryEmojiStorage(Data(legacy.utf8))).recents().map(\.string) == ["🍕", "🦊", "🚀"])
    }

    @Test func mergedKeysAddUp() {
        let json = #"{"version":1,"usage":{"👍":{"count":2,"score":2,"last":799999999},"👍🏽":{"count":3,"score":3,"last":799999999},"👍🏿":{"count":1,"score":1,"last":799999999}}}"#
        let storage = InMemoryEmojiStorage(Data(json.utf8))
        let s = make(storage)
        #expect(s.recents().map(\.string) == ["👍"])
        #expect(s.frequentlyUsed().map(\.score) == [6])
        s.recordUse(of: "👍")
        // The rewritten file has the one canonical key.
        let text = String(decoding: (try? storage.load()) ?? Data(), as: UTF8.self)
        #expect(!text.contains("👍🏽") && !text.contains("👍🏿") && text.contains("\"👍\""), "\(text)")
    }

    @Test func atTheCapNewPicksStayAndTheTotalHolds() {
        let s = make()
        let cap = EmojiSearcher.maxRememberedEntries
        for e in index.entries.prefix(cap) { s.recordUse(of: e.string); s.recordUse(of: e.string) }
        for n in 0..<20 {
            clock.advance(60)
            let fresh = index.entries[1000 + n].string
            #expect(s.recordUse(of: fresh))
            #expect(s.recents(limit: 1).first?.entry.string == fresh)
            #expect(s.search("", limit: 1).first?.entry.string == fresh)
            #expect(s.recents(limit: 10_000).count == cap)
        }
    }

    // MARK: recordUse input

    @Test func everyFormTheKitProducesIsAccepted() {
        let s = make()
        for e in index.entries where e.supportsSkinTone || e.category == .keyboard || e.category == .flags {
            for form in s.variants(of: e) {
                #expect(s.recordUse(of: form), "\(e.name) \(form)")
                #expect(s.skinTone(for: e) == EmojiText.skinTone(of: form))
            }
        }
        // The unqualified spelling of a listed emoji counts as that emoji.
        let t = make()
        #expect(t.recordUse(of: "\u{263A}"))
        #expect(t.recordUse(of: "\u{2764}"))
        #expect(t.recents().map(\.string) == ["❤️", "☺️"])
    }

    @Test func formsTheKitDoesNotProduceAreRejected() {
        let s = make()
        let rejected = ["", " ", "👍 ", " 👍", "👍👍", "🏽", "🏽👍", "👍🏽🏽", "\u{FE0F}👍", "⌘🏽", "❤️🏽", "🇫🇷🏽",
                        "🧑🏻‍🤝‍🧑🏿", "👪🏽", "💏🏽", "👨\u{200D}", "\u{1F1EB}", "thumbs up", "a", "\u{0}"]
        for junk in rejected {
            #expect(!s.recordUse(of: junk), "\(junk.unicodeScalars.map { String($0.value, radix: 16) })")
        }
        #expect(s.recents().isEmpty)
        #expect(index.entries.allSatisfy { s.skinTone(for: $0) == .none })
    }

    // MARK: Concurrency of the save

    @Test func theFileEndsUpWithTheLatestStateUnderConcurrentPicks() async {
        let storage = InMemoryEmojiStorage()
        let s = make(storage)
        let picks = index.entries.prefix(64).map(\.string)
        await withTaskGroup(of: Void.self) { group in
            for chunk in 0..<8 {
                group.addTask {
                    for (n, e) in picks.enumerated() where n % 8 == chunk {
                        s.recordUse(of: e)
                        _ = s.search("")
                        _ = s.search("heart")
                    }
                }
            }
        }
        #expect(s.persistenceError == nil)
        let live = s.recents(limit: 100).map(\.string)
        #expect(live.count == 64)
        #expect(make(storage).recents(limit: 100).map(\.string) == live)
    }
}

@Suite struct ReviewFixBuilderTests {
    /// Every one-grapheme string the system lists resolves to a bundled
    /// entry, apart from the documented exclusions. Reads `emojimeta.dat`
    /// read-only; skipped if it is not there or the table is from another
    /// macOS build.
    @Test func everySystemEmojiResolvesToAnEntryExceptTheDocumentedOnes() throws {
        guard let data = DirectoryEmojiSource.system.data(at: EmojiSourcePath.meta),
              let records = try? EmojiMetaParser.parse(data) else {
            print("[EmojiKit] emojimeta.dat not readable on this Mac: completeness not checked.")
            return
        }
        let index = EmojiIndex.bundled
        guard index.metadata["os"] == EmojiTableBuilder.currentOSDescription else {
            print("[EmojiKit] bundled table is from another macOS build: completeness not checked.")
            return
        }
        // Excluded, by lookup key (README, "Left out on purpose"):
        // the long forms that draw like 👬 👭 👫 🤝, and the per-person spellings the
        // system uses for toned couples, kisses, bunny-ear pairs and wrestlers.
        let excluded: Set<String> = Set(EmojiTableBuilder.visualDuplicates).union(
            ["🧑‍❤️‍💋‍🧑", "🧑‍❤️‍🧑", "🧑‍🐰‍🧑", "👨‍🐰‍👨", "👩‍🐰‍👩", "🧑‍🫯‍🧑", "👨‍🫯‍👨", "👩‍🫯‍👩"].map(EmojiText.lookupKey))
        var missing: [String] = [], skipped = 0, resolved = 0
        for r in records where r.string.count == 1 {
            if excluded.contains(EmojiText.lookupKey(r.string)) { skipped += 1; continue }
            if index.entry(for: r.string) == nil { missing.append(r.string) } else { resolved += 1 }
        }
        #expect(missing.isEmpty, "system emoji with no entry: \(missing.prefix(40).joined(separator: " "))")
        #expect(resolved > 3800)
        // 4 long forms with 25 tone pairs each (26 for 🫱‍🫲's own base), 8 spellings with 25 each.
        #expect(skipped < 320, "excluded \(skipped)")
        print("[EmojiKit] system list: \(records.count) records, \(resolved) resolve to an entry, \(skipped) excluded on purpose")
        // Every base form (no tone modifier) outside the exclusions is an entry under its own string or its qualified twin.
        let bases = records.filter { r in !r.string.unicodeScalars.contains(where: EmojiText.isToneModifier) && !excluded.contains(EmojiText.lookupKey(r.string)) }
        #expect(Set(bases.map { EmojiText.lookupKey($0.string) }).count == index.entries.filter { !$0.category.isTextSymbol }.count)
    }

    @Test func aBaseLinkedRecordWithoutAToneIsItsOwnEntry() throws {
        // 👩 with a hair-style variant linked to it, and that variant's own tone forms.
        var records = FakeResources.records
        let woman = records.count + 1
        records.append(.init(string: "👩", name: "WOMAN"))
        let redHair = records.count + 1
        records.append(.init(string: "👩‍🦰", baseIndex: woman))
        for tone in ["🏻", "🏼", "🏽", "🏾", "🏿"] { records.append(.init(string: "👩\(tone)‍🦰", baseIndex: redHair)) }
        for tone in ["🏻", "🏼", "🏽", "🏾", "🏿"] { records.append(.init(string: "👩\(tone)", baseIndex: woman)) }
        var names = BuilderTests.names
        names["👩‍🦰"] = "woman with red hair"
        let out = try withTemporaryDirectory { dir in
            try FakeResources.write(to: dir, meta: FakeResources.meta(records), names: names,
                                    keywords: [String(redHair): ["redhead": ["w": 3], "ginger": ["w": 1]]])
            return EmojiTableBuilder.build(source: DirectoryEmojiSource(root: dir), osDescription: "test OS")
        }
        let entry = try #require(out.entries.first { $0.string == "👩‍🦰" })
        #expect(entry.name == "woman with red hair")
        #expect(entry.keywords == ["redhead", "ginger"])
        #expect(entry.supportsSkinTone)
        #expect(entry.category == .smileysAndPeople)
        #expect(out.entries.first { $0.string == "👩" }?.supportsSkinTone == true)
        #expect(!out.entries.contains { $0.string.unicodeScalars.contains(where: EmojiText.isToneModifier) })
        let index = EmojiIndex(tableText: out.tableText)
        #expect(index.entry(for: "👩🏽‍🦰")?.string == "👩‍🦰")
        #expect(index.first("redhead") == "👩‍🦰")
    }

    @Test func saintGetsTheAbbreviationAsAKeyword() throws {
        let records = FakeResources.records + [.init(string: "🇱🇨"), .init(string: "🇸🇭")]
        var names = BuilderTests.names
        names["🇱🇨"] = "flag of Saint Lucia"
        names["🇸🇭"] = "flag of St. Helena"
        let out = try withTemporaryDirectory { dir in
            try FakeResources.write(to: dir, meta: FakeResources.meta(records), names: names, keywords: nil)
            return EmojiTableBuilder.build(source: DirectoryEmojiSource(root: dir), osDescription: "test OS")
        }
        #expect(out.entries.first { $0.string == "🇱🇨" }?.keywords == ["lc", "st"])
        #expect(out.entries.first { $0.string == "🇸🇭" }?.keywords == ["sh"])
    }

    @Test func fallbackFlagsAreTheRealOnesPlusTheSixSequences() {
        let out = EmojiTableBuilder.build(source: EmptyEmojiSource(), osDescription: "test")
        let flags = out.entries.filter { $0.category == .flags }
        let pairs = flags.filter { UnicodeEmoji.regionCode(ofFlag: $0.string) != nil }
        #expect(Set(pairs.compactMap { UnicodeEmoji.regionCode(ofFlag: $0.string) }).isSubset(of: Set(UnicodeEmoji.flagRegions)))
        #expect(pairs.count > 250 && pairs.count <= UnicodeEmoji.flagRegions.count)
        #expect(Set(UnicodeEmoji.flagRegions).count == UnicodeEmoji.flagRegions.count)
        #expect(!out.entries.contains { $0.string == UnicodeEmoji.flag("EZ") || $0.string == UnicodeEmoji.flag("QO") })
        for (string, name, _) in UnicodeEmoji.sequenceFlags {
            let e = out.entries.first { $0.string == string }
            #expect(e?.name == name)
            #expect(e?.category == .flags)
            #expect(string.count == 1)
        }
        let index = EmojiIndex(tableText: out.tableText)
        #expect(index.first("rainbow flag") == "🏳️‍🌈")
        #expect(index.first("pirate") == "🏴‍☠️")
        #expect(index.first("scotland") == "🏴󠁧󠁢󠁳󠁣󠁴󠁿")
        #expect(index.first("wales") == UnicodeEmoji.tagFlag("gbwls"))
        // With the system list available the same six are there too, spelled the same.
        for (string, _, _) in UnicodeEmoji.sequenceFlags { #expect(EmojiIndex.bundled.entry(for: string)?.string == string) }
    }
}
