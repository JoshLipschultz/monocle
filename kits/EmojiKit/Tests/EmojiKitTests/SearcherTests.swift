import Foundation
import Testing
@testable import EmojiKit

@Suite struct SearcherTests {
    let clock = FakeClock()

    func make(_ storage: any EmojiStorage = InMemoryEmojiStorage()) -> EmojiSearcher {
        EmojiSearcher(storage: storage, clock: clock)
    }

    // MARK: Lookups through the searcher

    @Test func lookups() {
        let s = make()
        #expect(s.search("thumbs up").first?.string == "👍")
        #expect(s.search("heart").first?.string == "❤️")
        #expect(s.search("flag france").first?.string == "🇫🇷")
        #expect(s.search("france").first?.string == "🇫🇷")
        #expect(s.search("command key").first?.string == "⌘")
        #expect(s.search("thumbs up").first?.entry.name == "thumbs up")
        #expect(s.search("zzzzqq").isEmpty)
        #expect(s.search("heart", limit: 0).isEmpty)
        #expect(s.search("heart", limit: -3).isEmpty)
        #expect(s.search("heart", limit: 7).count == 7)
        #expect(s.persistenceError == nil)
    }

    // MARK: Skin tones

    @Test func defaultToneAppliesToCapableEmojiOnly() {
        let s = make()
        #expect(s.defaultSkinTone == .none)
        s.setDefaultSkinTone(.medium)
        #expect(s.defaultSkinTone == .medium)
        #expect(s.search("thumbs up").first?.string == "👍🏽")
        #expect(s.search("thumbs up").first?.entry.string == "👍")
        #expect(s.search("heart").first?.string == "❤️")
        #expect(s.search("flag france").first?.string == "🇫🇷")
        #expect(s.search("family").allSatisfy { EmojiText.skinTone(of: $0.string) == .none || $0.entry.supportsSkinTone })
        // Every result is still one grapheme cluster.
        for q in ["hand", "person", "man", "woman", "wave", "detective", "holding hands"] {
            for r in s.search(q, limit: 100) {
                #expect(r.string.count == 1, "\(r.entry.name)")
                #expect(EmojiText.skinTone(of: r.string) == (r.entry.supportsSkinTone ? .medium : .none), "\(r.entry.name)")
            }
        }
    }

    @Test func variantsListsSixForms() throws {
        let s = make()
        let thumbs = try #require(s.index.entry(for: "👍"))
        #expect(s.variants(of: thumbs) == ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
        let heart = try #require(s.index.entry(for: "❤️"))
        #expect(s.variants(of: heart) == ["❤️"])
        let pointing = try #require(s.index.entry(for: "☝️"))
        #expect(s.variants(of: pointing)[3] == "\u{261D}\u{1F3FD}")
    }

    @Test func pickingAVariantIsRememberedForThatEmoji() throws {
        let s = make()
        s.setDefaultSkinTone(.light)
        #expect(s.recordUse(of: "👍🏿"))
        #expect(s.search("thumbs up").first?.string == "👍🏿")
        #expect(s.search("thumbs down").first?.string == "👎🏻") // others keep the default
        let thumbs = try #require(s.index.entry(for: "👍"))
        #expect(s.skinTone(for: thumbs) == .dark)
        // Picking the plain form is a choice too.
        s.recordUse(of: "👍")
        #expect(s.search("thumbs up").first?.string == "👍")
        // Picking the form that was shown changes nothing.
        s.recordUse(of: "👎🏻")
        #expect(s.search("thumbs down").first?.string == "👎🏻")
        // A new default clears per-emoji choices unless asked to keep them.
        s.recordUse(of: "👍🏿")
        s.setDefaultSkinTone(.medium, keepingPerEmojiChoices: true)
        #expect(s.search("thumbs up").first?.string == "👍🏿")
        s.setDefaultSkinTone(.medium)
        #expect(s.search("thumbs up").first?.string == "👍🏽")
    }

    @Test func toneOnAnEmojiWithoutTonesIsIgnored() {
        let s = make()
        #expect(s.recordUse(of: "❤️"))
        #expect(s.search("red heart").first?.string == "❤️")
        s.setDefaultSkinTone(.dark)
        #expect(s.search("red heart").first?.string == "❤️")
        #expect(s.search("em dash").first?.string == "—")
    }

    // MARK: Recents and frequency

    @Test func recentsAreNewestFirstAndDeduplicated() {
        let s = make()
        #expect(s.recents().isEmpty)
        for e in ["🚀", "🍕", "🚀", "⌘", "👍🏽"] {
            s.recordUse(of: e)
            clock.advance(60)
        }
        #expect(s.recents().map(\.string) == ["👍🏽", "⌘", "🚀", "🍕"])
        #expect(s.recents(limit: 2).map(\.string) == ["👍🏽", "⌘"])
        #expect(s.recents(limit: 0).isEmpty)
        #expect(s.recents(limit: -1).isEmpty)
        #expect(s.recents().map(\.entry.string) == ["👍", "⌘", "🚀", "🍕"])
    }

    @Test func emptyQueryShowsRecentsThenPopular() {
        let s = make()
        let fresh = s.search("", limit: 6).map(\.string)
        #expect(fresh.count == 6)
        s.recordUse(of: "🦊"); clock.advance(1)
        s.recordUse(of: "—"); clock.advance(1)
        let r = s.search("", limit: 6).map(\.string)
        #expect(Array(r.prefix(2)) == ["—", "🦊"])
        #expect(Array(r.dropFirst(2)) == Array(fresh.prefix(4)))
        #expect(Set(r).count == 6)
        #expect(s.search("  ", limit: 6).map(\.string) == r)
        #expect(s.search("", limit: 1).map(\.string) == ["—"])
    }

    @Test func frequentUseLiftsAnEntryAndFades() {
        let s = make()
        #expect(s.search("heart").first?.string == "❤️")
        for _ in 0..<5 { s.recordUse(of: "💔"); clock.advance(10) }
        #expect(s.search("heart").first?.string == "💔")
        #expect(s.frequentlyUsed().map(\.string) == ["💔"])
        // Text relevance still gates: usage cannot make a non-match appear.
        #expect(!s.search("pizza").contains { $0.string == "💔" })
        // A year later the habit has faded (30-day half-life) and the default order is back.
        clock.advance(days: 365)
        #expect(s.search("heart").first?.string == "❤️")
        #expect(s.recents().map(\.string) == ["💔"]) // still remembered as recent
    }

    @Test func frequentlyUsedOrdersByFadedCount() {
        let s = make()
        for _ in 0..<4 { s.recordUse(of: "🍕") }
        clock.advance(days: 90) // three half-lives: 4 uses fade to 0.5
        s.recordUse(of: "🚀")
        #expect(s.frequentlyUsed().map(\.string) == ["🚀", "🍕"])
        #expect(s.frequentlyUsed(limit: 1).map(\.string) == ["🚀"])
        #expect(s.frequentlyUsed(limit: 0).isEmpty)
        #expect(s.recents().map(\.string) == ["🚀", "🍕"])
    }

    @Test func forgetAndClear() {
        let s = make()
        s.recordUse(of: "🚀"); s.recordUse(of: "🍕"); s.recordUse(of: "👍🏽")
        s.forgetUse(of: "🚀")
        #expect(Set(s.recents().map(\.string)) == ["🍕", "👍🏽"])
        s.forgetUse(of: "not in the table")
        s.clearHistory()
        #expect(s.recents().isEmpty)
        #expect(s.frequentlyUsed().isEmpty)
        // The skin-tone choice survives clearing history.
        #expect(s.search("thumbs up").first?.string == "👍🏽")
    }

    @Test func unknownStringsAreNotRecorded() {
        let s = make()
        for junk in ["", "hello", "🏽", "\u{200D}", "👍👍", "\u{0}", String(repeating: "x", count: 10_000)] {
            #expect(!s.recordUse(of: junk), "\(junk.prefix(8))")
        }
        #expect(s.recents().isEmpty)
    }

    @Test func historyIsCapped() {
        let s = make()
        let all = s.index.entries
        for e in all.prefix(EmojiSearcher.maxRememberedEntries + 50) {
            s.recordUse(of: e.string)
            clock.advance(1)
        }
        let recents = s.recents(limit: 10_000)
        #expect(recents.count == EmojiSearcher.maxRememberedEntries)
        // The oldest were the ones dropped.
        #expect(!recents.contains { $0.entry.string == all[0].string })
        #expect(recents.first?.entry.string == all[EmojiSearcher.maxRememberedEntries + 49].string)
    }

    // MARK: Persistence

    @Test func stateSurvivesANewInstance() {
        let storage = InMemoryEmojiStorage()
        let a = make(storage)
        a.setDefaultSkinTone(.mediumDark)
        a.recordUse(of: "🚀"); clock.advance(5)
        a.recordUse(of: "👋🏻"); clock.advance(5)
        a.recordUse(of: "⌘")

        let b = make(storage)
        #expect(b.persistenceError == nil)
        #expect(b.defaultSkinTone == .mediumDark)
        #expect(b.recents().map(\.string) == ["⌘", "👋🏻", "🚀"])
        #expect(b.search("thumbs up").first?.string == "👍🏾")
        #expect(b.search("waving hand").first?.string == "👋🏻")
        #expect(b.search("", limit: 3).map(\.string) == ["⌘", "👋🏻", "🚀"])
    }

    @Test func fileStorageWritesOnlyItsOwnFileInTheGivenDirectory() throws {
        try withTemporaryDirectory { dir in
            let nested = dir.appendingPathComponent("does/not/exist/yet", isDirectory: true)
            let storage = FileEmojiStorage(directory: nested)
            #expect(try storage.load() == nil)
            let a = make(storage)
            #expect(a.persistenceError == nil)
            a.recordUse(of: "🍕")
            a.setDefaultSkinTone(.light)
            #expect(a.persistenceError == nil)
            #expect(try FileManager.default.contentsOfDirectory(atPath: nested.path) == ["emoji-usage.json"])
            // The file is plain JSON keyed by emoji string, not by table position.
            let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as? [String: Any])
            #expect(json["version"] as? Int == 1)
            #expect((json["usage"] as? [String: Any])?.keys.sorted() == ["🍕"])

            let b = make(FileEmojiStorage(directory: nested))
            #expect(b.recents().map(\.string) == ["🍕"])
            #expect(b.defaultSkinTone == .light)
        }
    }

    @Test func corruptOrForeignFilesMeanAFreshStart() throws {
        let bad: [Data] = [
            Data(), Data("not json".utf8), Data("{".utf8), Data("[]".utf8), Data("null".utf8),
            Data(#"{"version":0,"defaultSkinTone":3,"skinTones":{},"usage":{}}"#.utf8),
            Data(#"{"version":"2","usage":{}}"#.utf8),
            Data(#"{"version":1,"defaultSkinTone":"medium","skinTones":{},"usage":{}}"#.utf8),
            Data(#"{"version":1,"usage":{"👍":{"count":"x"}}}"#.utf8),
            Data([0xFF, 0xFE, 0x00, 0x01]),
            Data(repeating: 0x7B, count: 100_000),
        ]
        for data in bad {
            let storage = InMemoryEmojiStorage(data)
            let s = make(storage)
            #expect(s.persistenceError != nil)
            #expect(s.recents().isEmpty)
            #expect(s.defaultSkinTone == .none)
            #expect(s.search("thumbs up").first?.string == "👍")
            // The next pick replaces the bad file with a good one.
            s.recordUse(of: "🚀")
            #expect(s.persistenceError == nil)
            #expect(make(storage).recents().map(\.string) == ["🚀"])
        }
    }

    @Test func outOfRangeValuesInAnOtherwiseValidFileAreDropped() {
        let valid = #"{"version":1,"defaultSkinTone":9,"skinTones":{"👍":77,"👎":2},"usage":{"🚀":{"count":1,"score":1,"last":5},"gone":{"count":1,"score":1,"last":9},"🍕":{"count":1,"score":-4,"last":1}}}"#
        let t = make(InMemoryEmojiStorage(Data(valid.utf8)))
        #expect(t.persistenceError == nil)
        #expect(t.defaultSkinTone == .none)
        #expect(t.recents().map(\.string) == ["🚀"])
        #expect(t.search("thumbs down").first?.string == "👎🏼")
        #expect(t.search("thumbs up").first?.string == "👍")
    }

    @Test func failingStorageIsReportedAndSearchKeepsWorking() {
        let s = make(FailingStorage())
        #expect(s.persistenceError != nil)
        #expect(s.search("heart").first?.string == "❤️")
        #expect(s.recordUse(of: "🚀"))
        #expect(s.persistenceError?.contains("not saved") == true)
        #expect(s.recents().map(\.string) == ["🚀"]) // kept in memory for this run
        s.setDefaultSkinTone(.dark)
        #expect(s.search("thumbs up").first?.string == "👍🏿")
    }

    @Test func aClockThatGoesBackwardsDoesNotCorruptUsage() {
        let s = make()
        s.recordUse(of: "🚀")
        clock.advance(days: -400)
        s.recordUse(of: "🚀")
        s.recordUse(of: "🍕")
        #expect(Set(s.recents().map(\.string)) == ["🚀", "🍕"])
        #expect(s.frequentlyUsed().first?.string == "🚀")
        #expect(s.search("rocket").first?.string == "🚀")
    }

    @Test func customTableAndUsageBonus() {
        let index = EmojiIndex(entries: [
            EmojiEntry(string: "X", name: "blue ball", category: .objects),
            EmojiEntry(string: "Y", name: "red ball", category: .objects),
        ])
        let s = EmojiSearcher(index: index, storage: InMemoryEmojiStorage(), clock: clock)
        #expect(s.search("ball").map(\.string) == ["X", "Y"])
        s.recordUse(of: "Y")
        #expect(s.search("ball").map(\.string) == ["Y", "X"])
        #expect(s.search("blue ball").map(\.string) == ["X"])
        s.forgetUse(of: "Y")
        #expect(s.search("ball").map(\.string) == ["X", "Y"])
    }

    @Test func concurrentUseIsSafe() async {
        let s = make()
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<8 {
                group.addTask {
                    for j in 0..<50 {
                        _ = s.search(["heart", "flag", "th", "", "arrow"][(i + j) % 5], limit: 10)
                        if j % 5 == 0 { s.recordUse(of: ["🚀", "🍕", "👍🏽", "⌘"][(i + j) % 4]) }
                        if j % 17 == 0 { s.setDefaultSkinTone(EmojiSkinTone.allCases[(i + j) % 6], keepingPerEmojiChoices: true) }
                    }
                }
            }
        }
        #expect(s.recents().count <= 4)
        #expect(s.persistenceError == nil)
    }
}
