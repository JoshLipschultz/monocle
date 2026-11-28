import Foundation
import Testing
import LearningKit

private let chess = "/System/Applications/Chess.app"
private let chrome = "/Applications/Google Chrome.app"
private let calendar = "/System/Applications/Calendar.app"
private let cheatsheet = "/Users/me/Documents/cheatsheet.pdf"

/// Text scores as an fzf-style engine might give them for "ch": Chess is a
/// prefix match, Google Chrome a word-start match, so Chess wins on text by
/// two margins.
private let chRows: [(String, Double, ItemKind)] = [
    (chess, 100, .app), (cheatsheet, 90, .file), (chrome, 80, .app),
]

@Suite struct NormalizerTests {
    @Test func asciiIsTrimmedAndLowercased() {
        #expect(QueryNormalizer.normalize("  Ch \n") == "ch")
        #expect(QueryNormalizer.normalize("a  B") == "a  b")
        #expect(QueryNormalizer.normalize("") == "")
        #expect(QueryNormalizer.normalize(" \t\n") == "")
    }

    @Test func nonASCIIIsLowercasedAndComposed() {
        #expect(QueryNormalizer.normalize(" CAFÉ ") == "café")
        let decomposed = QueryNormalizer.normalize("Cafe\u{0301}")
        #expect(decomposed == "café")
        #expect(decomposed?.unicodeScalars.count == 4)
        #expect(QueryNormalizer.normalize("\u{00A0}x\u{2003}") == "x")
        #expect(QueryNormalizer.normalize("日本語") == "日本語")
    }

    @Test func idempotent() {
        for sample in ["", " A ", "Cafe\u{0301}", "ǅ", "İstanbul", "a\u{0000}b", "ﬁ", "  ß ", "👍🏽"] {
            let once = QueryNormalizer.normalize(sample)!
            #expect(QueryNormalizer.normalize(once) == once, "\(sample.debugDescription)")
        }
    }

    @Test func absurdlyLongInputIsRefused() {
        #expect(QueryNormalizer.normalize(String(repeating: "a", count: 10_000)) == nil)
        #expect(QueryNormalizer.normalize(String(repeating: "é", count: 10_000)) == nil)
    }

    @Test func caseAndSpacingVariantsShareLearning() {
        let h = Harness()
        h.store.recordPick(query: "CH", item: chrome)
        h.store.recordPick(query: " ch ", item: chrome)
        #expect(h.rank("Ch", chRows).first == chrome)
        #expect(h.store.learnedPicks().map(\.query) == ["ch"])
    }
}

@Suite struct ChessChromeScenario {
    /// The user's own example, step by step.
    @Test func learnsChromeForCh() {
        let h = Harness()

        // 1. Nothing learned: text order.
        #expect(h.rank("ch", chRows) == [chess, cheatsheet, chrome])

        // 2. The user arrows down to Google Chrome and picks it once.
        let first = h.store.recordPick(query: "ch", item: chrome)
        #expect(first == PickOutcome(learned: true, runLength: 1, overrideItem: nil))
        let afterOne = h.candidates("ch", chRows)
        let chromeOne = afterOne.first { $0.id == chrome }!
        // One pick: boost 0.5 * weight 2 = one margin, plus a little usage.
        #expect(abs(chromeOne.learnedBonus - margin) < 1e-9)
        #expect(chromeOne.usageBonus > 0 && chromeOne.usageBonus < margin)
        #expect(!chromeOne.isOverride)
        // It has overtaken the cheat sheet (one margin ahead on text) but not
        // Chess (two margins ahead): a growing boost, not yet a rule.
        #expect(afterOne.map(\.id) == [chess, chrome, cheatsheet])

        // 3. Picked again: twice in a row makes it the hard override.
        let second = h.store.recordPick(query: "ch", item: chrome)
        #expect(second == PickOutcome(learned: true, runLength: 2, overrideItem: chrome))
        let afterTwo = h.candidates("ch", chRows)
        #expect(afterTwo.map(\.id) == [chrome, chess, cheatsheet])
        #expect(afterTwo[0].isOverride)
        #expect(afterTwo[0].score >= afterTwo[1].score + margin)

        // 4. Even a far better text match cannot dislodge the override.
        let rows = chRows + [("/Applications/ch.app", 10_000, .app)]
        #expect(h.rank("ch", rows).first == chrome)

        // 5. Once picking Chess for "ch" just once does not flip it back.
        h.store.recordPick(query: "ch", item: chess)
        #expect(h.rank("ch", chRows).first == chrome)

        // 6. Picking Chess twice running does.
        h.store.recordPick(query: "ch", item: chess)
        #expect(h.rank("ch", chRows).first == chess)
        #expect(h.candidates("ch", chRows)[0].isOverride)
    }

    @Test func growingSaturatingBoost() {
        let h = Harness()
        var bonuses: [Double] = []
        // Alternate with another item so no override forms.
        for _ in 0..<6 {
            h.store.recordPick(query: "ch", item: chrome)
            h.store.recordPick(query: "ch", item: calendar)
            let c = h.candidates("ch", chRows).first { $0.id == chrome }!
            #expect(!c.isOverride)
            bonuses.append(c.learnedBonus)
        }
        for (a, b) in zip(bonuses, bonuses.dropFirst()) { #expect(b > a) }
        #expect(bonuses.last! < margin * 2)
        #expect(abs(bonuses[0] - margin) < 1e-9)
        #expect(abs(bonuses[1] - margin * 1.5) < 1e-9)
    }

    @Test func scoresAreMonotoneWithOrder() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "c", item: cheatsheet)
        let c = h.candidates("ch", chRows)
        for (a, b) in zip(c, c.dropFirst()) { #expect(a.score >= b.score) }
    }
}

@Suite struct AntiFlappingTests {
    /// Each sequence of picks for "ch" and the expected override owner,
    /// checked live and again after a save and reload.
    @Test(arguments: [
        (["A", "A"], "A"),
        (["A", "A", "B"], "A"),
        (["A", "A", "B", "A", "B"], "A"),
        (["A", "A", "B", "C", "B"], "A"),
        (["A", "A", "B", "B"], "B"),
        (["A", "B", "A", "B"], nil),
        (["A"], nil),
        (["A", "A", "A", "B", "B", "B", "A"], "B"),
    ] as [([String], String?)])
    func overrideSequence(_ picks: [String], _ expected: String?) throws {
        var h = Harness()
        for p in picks { h.store.recordPick(query: "ch", item: p) }
        // B and C get a huge text lead so only an override can put A first.
        let rows: [(String, Double, ItemKind)] = [("C", 300, .app), ("B", 200, .app), ("A", 100, .app)]
        func check(_ label: String) {
            let c = h.candidates("ch", rows)
            if let expected {
                #expect(c[0].id == expected, "\(label) \(picks)")
                #expect(c[0].isOverride, "\(label) \(picks)")
            } else {
                #expect(!c.contains { $0.isOverride }, "\(label) \(picks)")
            }
        }
        check("live")
        try h.reload()
        check("reloaded")
        // The run state survives a reload too: one more pick of the last
        // item continues its run.
        if picks.count >= 1 {
            let last = picks.last!
            var run = 0
            for p in picks.reversed() { if p == last { run += 1 } else { break } }
            #expect(h.store.recordPick(query: "ch", item: last).runLength == run + 1)
        }
    }

    @Test func overrideAbsentFromCandidatesDoesNothingAndIsKept() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        let without = chRows.filter { $0.0 != chrome }
        let c = h.candidates("ch", without)
        #expect(c.map(\.id) == [chess, cheatsheet])
        #expect(!c.contains { $0.isOverride })
        #expect(h.rank("ch", chRows).first == chrome)
    }

    @Test func overrideIsPerExactQueryAndNotCarried() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        for q in ["c", "chr"] {
            let c = h.candidates(q, chRows)
            #expect(!c.contains { $0.isOverride }, "\(q)")
        }
    }
}

@Suite struct NeighbourCarryTests {
    private func bonus(_ h: Harness, _ q: String, _ id: String = chrome) -> Double {
        h.candidates(q, chRows).first { $0.id == id }!.learnedBonus
    }

    @Test func chHelpsShorterAndLongerProportionally() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        let exact = bonus(h, "ch")
        #expect(abs(exact - margin) < 1e-9)
        #expect(abs(bonus(h, "c") - exact * 0.5) < 1e-9)
        #expect(abs(bonus(h, "chr") - exact * 0.5) < 1e-9)
        #expect(abs(bonus(h, "chro") - exact * 0.25) < 1e-9)
        #expect(abs(bonus(h, "chrom") - exact * 0.125) < 1e-9)
        #expect(bonus(h, "chrome") == 0)  // distance 4 > maxCarryDistance 3
        #expect(bonus(h, "x") == 0)
        #expect(bonus(h, "cx") == 0)       // not a prefix or extension
    }

    @Test func longQueryHelpsItsPrefixes() {
        let h = Harness()
        h.store.recordPick(query: "chrome", item: chrome)
        #expect(abs(bonus(h, "chr") - margin * 0.125) < 1e-9)
        #expect(abs(bonus(h, "chrom") - margin * 0.5) < 1e-9)
        #expect(bonus(h, "ch") == 0)
    }

    @Test func neighboursCombineByMaximumNotSum() {
        let h = Harness()
        h.store.recordPick(query: "c", item: chrome)
        h.store.recordPick(query: "chr", item: chrome)
        h.store.recordPick(query: "chro", item: chrome)
        // "ch": two distance-1 neighbours and one distance-2; max = 0.5 share.
        #expect(abs(bonus(h, "ch") - margin * 0.5) < 1e-9)
        // Exact beats any neighbour.
        h.store.recordPick(query: "ch", item: chrome)
        #expect(abs(bonus(h, "ch") - margin) < 1e-9)
    }

    @Test func carryWorksForNonASCIIByCharacter() {
        let h = Harness()
        h.store.recordPick(query: "éé", item: "x")
        let rows: [(String, Double, ItemKind)] = [("x", 0, .file)]
        func b(_ q: String) -> Double { h.candidates(q, rows)[0].learnedBonus }
        #expect(abs(b("é") - margin * 0.5) < 1e-9)
        #expect(abs(b("ééé") - margin * 0.5) < 1e-9)
        #expect(abs(b("éééé") - margin * 0.25) < 1e-9)
    }

    @Test func carryCanBeTurnedOff() {
        let h = Harness(config: makeConfig { $0.maxCarryDistance = 0 })
        h.store.recordPick(query: "ch", item: chrome)
        #expect(bonus(h, "c") == 0)
        #expect(bonus(h, "chr") == 0)
        #expect(bonus(h, "ch") > 0)
    }

    @Test func extensionScanIsBounded() {
        let h = Harness(config: makeConfig { $0.maxExtensionsScanned = 2 })
        for s in ["ca", "cb", "cc", "cd", "ce"] { h.store.recordPick(query: s, item: "item-\(s)") }
        let rows = ["ca", "cb", "cc", "cd", "ce"].map { ("item-\($0)", 0.0, ItemKind.file) }
        let boosted = h.candidates("c", rows).filter { $0.learnedBonus > 0 }
        #expect(boosted.count == 2)
    }
}

@Suite struct UsageTests {
    @Test func heavyUsageNeverBeatsAClearlyBetterTextMatch() {
        let h = Harness(config: makeConfig { $0.usageWeight = 50 })  // clamped to 0.9
        for _ in 0..<10_000 { h.store.recordPick(query: "", item: "heavy") }
        let c = h.candidates("zz", [("better", 100 + margin, .file), ("heavy", 100, .file)])
        #expect(c.map(\.id) == ["better", "heavy"])
        #expect(c[1].usageBonus < margin)
        #expect(h.store.config.usageWeight == LearningConfig.maxUsageWeight)
    }

    @Test func usageBreaksTies() {
        let h = Harness()
        h.store.recordPick(query: "something else", item: "b")
        #expect(h.rank("q", [("a", 50, .file), ("b", 50, .file)]) == ["b", "a"])
        #expect(h.rank("q", [("a", 50.5, .file), ("b", 50, .file)]) == ["b", "a"])
        #expect(h.rank("q", [("a", 60, .file), ("b", 50, .file)]) == ["a", "b"])
    }

    @Test func appsBeforeFilesOnEqualScoresAndOtherwiseStable() {
        let h = Harness()
        let rows: [(String, Double, ItemKind)] = [
            ("f1", 5, .file), ("o1", 5, .other), ("a1", 5, .app), ("f2", 5, .file), ("a2", 5, .app),
        ]
        #expect(h.rank("x", rows) == ["a1", "a2", "f1", "f2", "o1"])
    }

    @Test func pickWithEmptyOrOverlongQueryCountsOnlyAsUsage() {
        let h = Harness()
        #expect(h.store.recordPick(query: "", item: "a") == PickOutcome(learned: false, runLength: 0, overrideItem: nil))
        let long = String(repeating: "q", count: 65)
        #expect(!h.store.recordPick(query: long, item: "a").learned)
        #expect(h.store.learnedPicks().isEmpty)
        #expect(h.store.usageEntries().first?.item == "a")
        #expect(abs(h.store.usageEntries().first!.score - 2) < 1e-9)
    }
}

@Suite struct DecayTests {
    @Test func usageHalvesEveryThirtyDays() {
        let h = Harness()
        h.store.recordPick(query: "", item: "a")
        #expect(abs(h.store.usageEntries()[0].score - 1) < 1e-9)
        h.clock.advance(days: 30)
        #expect(abs(h.store.usageEntries()[0].score - 0.5) < 1e-9)
        h.clock.advance(days: 60)
        #expect(abs(h.store.usageEntries()[0].score - 0.125) < 1e-9)
        // A new pick adds 1 to the decayed score; stored as one number.
        h.store.recordPick(query: "", item: "a")
        #expect(abs(h.store.usageEntries()[0].score - 1.125) < 1e-9)
    }

    @Test func overMonthsRecentUseOvertakesOldHeavyUse() {
        let h = Harness()
        for _ in 0..<8 { h.store.recordPick(query: "", item: "old") }
        h.clock.advance(days: 120)  // 8 * 2^-4 = 0.5
        h.store.recordPick(query: "", item: "new")
        #expect(h.rank("x", [("old", 1, .file), ("new", 1, .file)]) == ["new", "old"])
    }

    @Test func learnedBoostFadesButOverrideHolds() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        let fresh = h.candidates("ch", chRows).first { $0.id == chrome }!.learnedBonus
        h.clock.advance(days: 90)
        let later = h.candidates("ch", chRows)
        #expect(abs(later.first { $0.id == chrome }!.learnedBonus - fresh / 2) < 1e-6)
        #expect(later[0].id == chrome && later[0].isOverride)
        // Neighbour boosts fade the same way.
        #expect(abs(h.candidates("c", chRows).first { $0.id == chrome }!.learnedBonus - fresh / 4) < 1e-6)
    }

    @Test func stalePicksAndUsageArePrunedOnReloadAfterAYear() throws {
        var h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        h.clock.advance(days: 200)
        h.store.recordPick(query: "fi", item: "finder")
        h.clock.advance(days: 170)  // "ch" last picked 370 days ago
        try h.reload()
        #expect(h.store.learnedPicks().map(\.query) == ["fi"])
        #expect(h.store.usageEntries().map(\.item) == ["finder"])  // chrome's usage fell below 0.01
        #expect(h.rank("ch", chRows).first == chess)
    }

    @Test func clockGoingBackwardsIsHarmless() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.clock.advance(days: -10)
        h.store.recordPick(query: "ch", item: chrome)
        let c = h.candidates("ch", chRows)
        #expect(c[0].id == chrome)
        #expect(c[0].score.isFinite)
        #expect(h.store.usageEntries()[0].score <= 2 + 1e-9)
    }
}

@Suite struct ForgetTests {
    @Test func forgetOnePairIncludingItsNeighbours() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "chr", item: chrome)
        h.store.recordPick(query: "ch", item: calendar)
        h.store.recordPick(query: "goo", item: chrome)
        #expect(h.store.forget(query: "CH", item: chrome))
        let c = h.candidates("ch", chRows + [(calendar, 0, .app)])
        #expect(c.first { $0.id == chrome }!.learnedBonus == 0)
        #expect(!c.contains { $0.isOverride })
        // Other items for the query, and unrelated queries, are kept.
        #expect(c.first { $0.id == calendar }!.learnedBonus > 0)
        #expect(Set(h.store.learnedPicks().map { "\($0.query)>\($0.item)" }) == ["ch>\(calendar)", "goo>\(chrome)"])
        // Usage is kept.
        #expect(h.store.usageEntries().contains { $0.item == chrome })
        #expect(!h.store.forget(query: "ch", item: chrome))
        #expect(!h.store.forget(query: "", item: chrome))
    }

    @Test func forgetExactOnly() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "chr", item: chrome)
        h.store.forget(query: "ch", item: chrome, includingNeighbours: false)
        #expect(h.store.learnedPicks().map(\.query) == ["chr"])
    }

    @Test func forgetItemEverywhere() {
        let h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "goo", item: chrome)
        h.store.recordPick(query: "ch", item: chess)
        #expect(h.store.forget(item: chrome))
        #expect(h.store.learnedPicks().map(\.item) == [chess])
        #expect(h.store.usageEntries().map(\.item) == [chess])
        #expect(!h.store.forget(item: chrome))
    }

    @Test func removeItemsThatDisappeared() {
        let h = Harness()
        h.store.recordPick(query: "a", item: "/gone/1")
        h.store.recordPick(query: "b", item: "/gone/2")
        h.store.recordPick(query: "c", item: "/here/3")
        let removed = h.store.removeItems { $0.hasPrefix("/gone/") }
        #expect(removed == 2)
        #expect(h.store.learnedPicks().map(\.item) == ["/here/3"])
    }

    @Test func resetAll() throws {
        var h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.resetAll()
        #expect(h.store.learnedPicks().isEmpty && h.store.usageEntries().isEmpty)
        try h.reload()
        #expect(h.store.learnedPicks().isEmpty && h.store.usageEntries().isEmpty)
    }

    @Test func forgetSurvivesReload() throws {
        var h = Harness()
        h.store.recordPick(query: "ch", item: chrome)
        h.store.recordPick(query: "ch", item: chrome)
        try h.store.flush()
        h.store.forget(query: "ch", item: chrome)
        // Forget asks for an immediate write; run it as the scheduler would.
        #expect(h.scheduler.delays.last == 0)
        h.scheduler.runAll()
        #expect(!h.store.hasUnsavedChanges)
        h.store = LearningStore(config: h.config, storage: h.storage, clock: h.clock, scheduler: h.scheduler)
        #expect(h.rank("ch", chRows).first == chess)
        try h.reload()
    }
}

@Suite struct ListingAndInputTests {
    @Test func listingShowsCountsDatesAndOverride() {
        let h = Harness()
        let t0 = h.clock.now()
        h.store.recordPick(query: "ch", item: chrome)
        h.clock.advance(seconds: 60)
        h.store.recordPick(query: "ch", item: chrome)
        h.clock.advance(seconds: 60)
        h.store.recordPick(query: "ch", item: chess)
        let list = h.store.learnedPicks()
        #expect(list == [
            LearnedPick(query: "ch", item: chess, count: 1, lastUsed: t0.addingTimeInterval(120), isOverride: false),
            LearnedPick(query: "ch", item: chrome, count: 2, lastUsed: t0.addingTimeInterval(60), isOverride: true),
        ])
        #expect(h.store.usageEntries().map(\.item) == [chrome, chess])
    }

    @Test func malformedCandidatesAndIds() {
        let h = Harness()
        #expect(!h.store.recordPick(query: "ch", item: "").learned)
        #expect(!h.store.recordPick(query: "ch", item: String(repeating: "x", count: 5_000)).learned)
        #expect(h.store.learnedPicks().isEmpty && h.store.usageEntries().isEmpty)
        #expect(h.scheduler.pending == 0)

        var empty: [Candidate] = []
        h.store.adjust(query: "ch", candidates: &empty)
        #expect(empty.isEmpty)

        h.store.recordPick(query: "ch", item: "dup")
        h.store.recordPick(query: "ch", item: "dup")
        let c = h.candidates("ch", [
            ("nan", .nan, .file), ("dup", 1, .file), ("inf", .infinity, .app), ("dup", 2, .file), ("neg", -.infinity, .app),
        ])
        #expect(c[0].id == "dup" && c[0].isOverride)
        #expect(c.filter(\.isOverride).count == 1)
        #expect(c[1].id == "inf")
        #expect(c.last!.id == "nan" || c.last!.id == "neg")
        #expect(c.count == 5)
    }

    @Test func itemIdsCompareByCanonicalEquivalence() {
        let h = Harness()
        let nfc = "/Users/me/Documents/caf\u{00E9}.txt"
        let nfd = "/Users/me/Documents/cafe\u{0301}.txt"
        h.store.recordPick(query: "caf", item: nfc)
        h.store.recordPick(query: "caf", item: nfc)
        let c = h.candidates("caf", [("other", 100, .file), (nfd, 1, .file)])
        #expect(c[0].id == nfd && c[0].isOverride)
    }

    @Test func boundsArePerQueryAndGlobal() {
        let h = Harness(config: makeConfig {
            $0.maxPicksPerQuery = 3
            $0.maxQueries = 10
            $0.maxUsageItems = 10
        })
        h.store.recordPick(query: "q", item: "keep")
        h.store.recordPick(query: "q", item: "keep")
        for i in 0..<6 {
            h.clock.advance(seconds: 1)
            h.store.recordPick(query: "q", item: "i\(i)")
        }
        let q = h.store.learnedPicks().filter { $0.query == "q" }
        #expect(q.count == 3)
        #expect(q.contains { $0.item == "keep" && $0.isOverride })
        for i in 0..<30 {
            h.clock.advance(seconds: 1)
            h.store.recordPick(query: "query\(i)", item: "u\(i)")
        }
        #expect(Set(h.store.learnedPicks().map(\.query)).count <= 10)
        #expect(h.store.learnedPicks().contains { $0.query == "query29" })
        #expect(h.store.usageEntries().count <= 10)
        #expect(h.store.usageEntries().contains { $0.item == "u29" })
    }

    @Test func badConfigIsSanitised() {
        var c = LearningConfig(clearTextMargin: .nan)
        c.overrideRunLength = -3
        c.carryFactor = 7
        c.maxCarryDistance = 99
        c.usageHalfLife = -1
        let s = c.sanitized
        #expect(s.clearTextMargin == 1)
        #expect(s.overrideRunLength == 1)
        #expect(s.carryFactor == 1)
        #expect(s.maxCarryDistance == 8)
        #expect(s.usageHalfLife == 30 * 86_400)
    }

    @Test func concurrentUseIsSafe() async {
        let h = Harness()
        let store = h.store
        await withTaskGroup(of: Void.self) { group in
            for t in 0..<8 {
                group.addTask {
                    for i in 0..<300 {
                        if i % 3 == 0 {
                            store.recordPick(query: "q\(i % 7)", item: "item\(t)")
                        } else {
                            var c = (0..<20).map { Candidate(id: "item\($0)", textScore: Double($0), kind: .file) }
                            store.adjust(query: "q\(i % 7)", candidates: &c)
                            #expect(c.count == 20)
                        }
                    }
                }
            }
        }
        #expect(!store.learnedPicks().isEmpty)
    }
}
