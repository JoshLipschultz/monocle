import Foundation
import Testing
@testable import LearningKit

@Suite struct Forgetting {
    func taught() -> Env {
        let env = Env()
        let s = env.store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chess)
        s.recordPick(query: "go", itemID: chrome)
        s.recordPick(query: "sa", itemID: "/Applications/Safari.app")
        return env
    }

    @Test func forgetOneQueryItemPair() {
        let env = taught()
        let s = env.store
        s.forget(query: "CH", itemID: chrome)  // normalised like typing
        #expect(s.learnedItems(for: "ch").overrideID == nil)
        #expect(s.adjusted("ch", [cand(chrome, 0)])[0].learnedBoost == 0)
        // Chess for "ch", Chrome for "go", and Chrome's usage are kept.
        #expect(s.learnedPicks().contains { $0.query == "ch" && $0.itemID == chess })
        #expect(s.learnedPicks().contains { $0.query == "go" && $0.itemID == chrome })
        #expect(s.usage().contains { $0.itemID == chrome })
        // The run was reset with it: one more Chess pick is a run of 2 from Chess's last pick.
        s.recordPick(query: "ch", itemID: chess)
        #expect(s.learnedItems(for: "ch").overrideID == chess)
    }

    @Test func forgettingTheRunHolderResetsTheRun() {
        let env = Env()
        let s = env.store
        s.recordPick(query: "q", itemID: "x")
        s.forget(query: "q", itemID: "x")
        s.recordPick(query: "q", itemID: "x")
        #expect(s.learnedItems(for: "q").overrideID == nil)
    }

    @Test func forgetUnknownIsANoOp() {
        let env = taught()
        env.scheduler.runAll()
        env.store.forget(query: "zz", itemID: chrome)
        env.store.forget(query: "ch", itemID: "nope")
        env.store.forget(itemID: "nope")
        #expect(!env.store.hasUnsavedChanges)
    }

    @Test func forgetLastPickRemovesQuery() {
        let env = taught()
        env.store.forget(query: "sa", itemID: "/Applications/Safari.app")
        #expect(!env.store.learnedPicks().contains { $0.query == "sa" })
        // The item's usage survives (it is still recent).
        #expect(env.store.usage().contains { $0.itemID == "/Applications/Safari.app" })
    }

    @Test func forgetItemEverywhere() {
        let env = taught()
        let s = env.store
        s.forget(itemID: chrome)
        #expect(!s.learnedPicks().contains { $0.itemID == chrome })
        #expect(!s.usage().contains { $0.itemID == chrome })
        #expect(s.learnedItems(for: "ch").overrideID == nil)
        #expect(s.learnedPicks().contains { $0.itemID == chess })
        // The surviving data still ranks correctly after renumbering.
        s.recordPick(query: "ch", itemID: chess)
        #expect(s.ranked("ch", [cand(chrome, 100), cand(chess, 0)]) == [chess, chrome])
        #expect(s.ranked("sa", [cand("b", 10.5), cand("/Applications/Safari.app", 0)]).first == "/Applications/Safari.app")
    }

    @Test func forgetUsageKeepsThePicks() {
        let env = taught()
        let s = env.store
        s.forgetUsage(itemID: chrome)
        #expect(s.usage().first { $0.itemID == chrome }?.score == 0, "never used, as far as usage goes")
        #expect(s.learnedPicks().contains { $0.itemID == chrome && $0.query == "ch" })
        #expect(s.learnedItems(for: "ch").overrideID == chrome)
        // An item nothing but its usage kept is gone altogether.
        s.forgetUsage(itemID: "/Applications/Safari.app")
        s.forget(query: "sa", itemID: "/Applications/Safari.app")
        #expect(!s.usage().contains { $0.itemID == "/Applications/Safari.app" })
        // Used again: counted again.
        s.recordPick(query: "", itemID: chrome)
        #expect((s.usage().first { $0.itemID == chrome }?.score ?? 0) > 0)
    }

    @Test func forgetItemsWherePredicate() {
        let env = taught()
        env.store.forgetItems { $0.hasPrefix("/System") }
        #expect(!env.store.usage().contains { $0.itemID == chess })
        #expect(env.store.usage().contains { $0.itemID == chrome })
    }

    @Test func resetAll() {
        let env = taught()
        env.store.resetAll()
        #expect(env.store.learnedPicks().isEmpty)
        #expect(env.store.usage().isEmpty)
        #expect(env.store.ranked("ch", chResults()) == [chess, chrome, cheatsheet])
        env.scheduler.runAll()
        #expect(env.reopened().learnedPicks().isEmpty)
        // Usable after reset.
        env.store.recordPick(query: "ch", itemID: chrome)
        #expect(env.store.learnedPicks().count == 1)
    }
}

@Suite struct RankingEdges {
    @Test func emptyCandidates() {
        let s = Env().store
        var c: [Candidate] = []
        s.adjust(query: "ch", candidates: &c)
        #expect(c.isEmpty)
    }

    @Test func emptyStoreKeepsOrderAndScores() {
        let s = Env().store
        let r = s.adjusted("x", [cand("a", 3), cand("b", 2), cand("c", 1)])
        #expect(r.map(\.id) == ["a", "b", "c"])
        #expect(r.map(\.score) == [3, 2, 1])
    }

    @Test func sortsUnsortedInput() {
        let s = Env().store
        #expect(s.ranked("x", [cand("a", 1), cand("b", 3), cand("c", 2)]) == ["b", "c", "a"])
    }

    @Test func tiesBreakOnKindThenIncomingOrder() {
        let s = Env().store
        let r = s.ranked("x", [cand("f1", 5, .file), cand("a1", 5, .app), cand("f2", 5, .file),
                               cand("a2", 5, .app), cand("o", 5, .other), cand("d", 5, .folder)])
        #expect(r == ["a1", "a2", "d", "f1", "f2", "o"])
    }

    @Test func nanAndInfiniteScores() {
        let s = Env().store
        let r = s.adjusted("x", [cand("nan", .nan), cand("inf", .infinity), cand("neg", -.infinity), cand("one", 1)])
        #expect(r.map(\.id) == ["inf", "one", "nan", "neg"] || r.map(\.id) == ["inf", "one", "neg", "nan"])
        #expect(r.first { $0.id == "nan" }!.score == -.infinity)
        // Deterministic: nan and -inf tie; stable order keeps nan (earlier) first.
        #expect(r.map(\.id) == ["inf", "one", "nan", "neg"])
    }

    @Test func overrideWithNaNTextStillFirst() {
        let s = Env().store
        s.recordPick(query: "q", itemID: "x")
        s.recordPick(query: "q", itemID: "x")
        let r = s.adjusted("q", [cand("a", 10), cand("x", .nan)])
        #expect(r.map(\.id) == ["x", "a"])
    }

    @Test func duplicateIdsOnlyOneOverride() {
        let s = Env().store
        s.recordPick(query: "q", itemID: "x")
        s.recordPick(query: "q", itemID: "x")
        let r = s.adjusted("q", [cand("a", 10), cand("x", 1), cand("x", 2)])
        #expect(r.filter(\.isOverride).count == 1)
        #expect(r[0].id == "x" && r[0].isOverride)
    }

    @Test func reAdjustingIsIdempotent() {
        let env = Env()
        env.store.recordPick(query: "ch", itemID: chrome)
        env.store.recordPick(query: "ch", itemID: chrome)
        var c = chResults()
        env.store.adjust(query: "ch", candidates: &c)
        let once = c
        env.store.adjust(query: "ch", candidates: &c)
        #expect(c == once)
    }

    @Test func largeKUsesStableFallbackSort() {
        let s = Env().store
        var input: [Candidate] = []
        for i in 0..<200 { input.append(cand("id\(i)", Double(i % 7), i % 2 == 0 ? .app : .file)) }
        let r = s.adjusted("x", input)
        // Reference: sort by (score desc, kind asc, index asc).
        let expected = input.enumerated().sorted {
            if $0.element.textScore != $1.element.textScore { return $0.element.textScore > $1.element.textScore }
            if $0.element.kind.rawValue != $1.element.kind.rawValue { return $0.element.kind.rawValue < $1.element.kind.rawValue }
            return $0.offset < $1.offset
        }.map(\.element.id)
        #expect(r.map(\.id) == expected)
        // Same answer from the insertion-sort path on a 60-element slice.
        let small = Array(input.prefix(60))
        let expectedSmall = small.enumerated().sorted {
            if $0.element.textScore != $1.element.textScore { return $0.element.textScore > $1.element.textScore }
            if $0.element.kind.rawValue != $1.element.kind.rawValue { return $0.element.kind.rawValue < $1.element.kind.rawValue }
            return $0.offset < $1.offset
        }.map(\.element.id)
        #expect(s.ranked("x", small) == expectedSmall)
    }

    @Test func disappearedItemsAreSimplyAbsent() {
        let s = Env().store
        s.recordPick(query: "q", itemID: "/gone/file.txt")
        s.recordPick(query: "q", itemID: "/gone/file.txt")
        #expect(s.ranked("q", [cand("b", 2), cand("a", 1)]) == ["b", "a"])
    }

    @Test func badTuningIsSanitised() {
        var t = LearningTuning()
        t.scoreUnit = .nan
        t.carryPerStep = 7
        t.maxNeighbourDistance = -3
        t.frecencyHalfLife = 0
        t.frecencyBonusMax = .infinity
        t.pickBoostMax = -1
        let env = Env(tuning: t)
        env.store.recordPick(query: "q", itemID: "x")
        let r = env.store.adjusted("q", [cand("x", 1), cand("y", 1)])
        #expect(r.allSatisfy { $0.score.isFinite })
        #expect(r[0].learnedBoost == 0)
    }
}

@Suite struct Normalisation {
    @Test func rules() {
        #expect(QueryNormalizer.normalize("  Google   Chrome ") == "google chrome")
        #expect(QueryNormalizer.normalize("\tCH\n") == "ch")
        #expect(QueryNormalizer.normalize("") == "")
        #expect(QueryNormalizer.normalize("   ") == "")
        #expect(QueryNormalizer.normalize("CAFÉ") == "café")
        // NFD input becomes NFC.
        #expect(QueryNormalizer.normalize("cafe\u{301}") == "café")
        #expect(QueryNormalizer.normalize("cafe\u{301}").utf8.count == 5)
        #expect(QueryNormalizer.normalize("ÉCOLE\u{00A0}Été") == "école été")
        #expect(QueryNormalizer.normalize(String(repeating: "a", count: 2_000)) == "")
    }

    @Test func fastPathMatchesGeneralPathOnASCII() {
        var rng = SystemRandomNumberGenerator()
        let alphabet = Array("aZ09 \t\n\r-_.!~QzM ".utf8) + [0x0B, 0x0C, 0x7F, 0x01]
        for _ in 0..<5_000 {
            let n = Int.random(in: 0...24, using: &rng)
            let bytes = (0..<n).map { _ in alphabet.randomElement(using: &rng)! }
            let s = String(decoding: bytes, as: UTF8.self)
            #expect(QueryNormalizer.normalize(s) == QueryNormalizer.generalNormalize(s), "input: \(bytes)")
        }
        for b in UInt8(0)...UInt8(0x7F) {
            let s = String(decoding: [0x20, b, 0x41, b, 0x20], as: UTF8.self)
            #expect(QueryNormalizer.normalize(s) == QueryNormalizer.generalNormalize(s), "byte \(b)")
        }
    }

    @Test func recordAndAdjustAgreeOnKeys() {
        let s = Env().store
        s.recordPick(query: "Café\u{301}", itemID: "x")  // weird but normalises to "cafe\u{301}" NFC
        s.recordPick(query: "  CAFÉ\u{301}  ", itemID: "x")
        #expect(s.learnedPicks().count == 1)
        #expect(s.adjusted("café\u{301}", [cand("x", 0)])[0].isOverride)
    }
}

@Suite struct ForgetAndNeighbours {
    @Test func forgetExactLeavesNeighbourCarryAndReportsIt() {
        let s = Env().store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "chr", itemID: chrome)
        #expect(s.forget(query: "ch", itemID: chrome))
        // Still boosted for "ch" by the "chr" pick (half strength).
        let b = s.adjusted("ch", [cand(chrome, 0)])[0].learnedBoost
        #expect(abs(b - 1.5 * 8 * 0.5) < 1e-9)
        // A second forget for "ch" finds nothing: the adapter can fall back.
        #expect(!s.forget(query: "ch", itemID: chrome))
        s.forget(itemID: chrome)
        #expect(s.adjusted("ch", [cand(chrome, 0)])[0].learnedBoost == 0)
    }
}
