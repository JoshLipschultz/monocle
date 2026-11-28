import Foundation
import Testing
@testable import LearningKit

@Suite struct NeighbourCarry {
    let unit = 8.0

    func boost(_ s: LearningStore, _ q: String, _ id: String) -> Double {
        s.adjusted(q, [cand(id, 0)])[0].learnedBoost
    }

    @Test func learningChHelpsCAndChrProportionally() {
        let s = Env().store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        let exact = boost(s, "ch", chrome)
        #expect(abs(exact - 2.25 * unit) < 1e-9)
        // One character away: half. Two: a quarter. Three: nothing (max distance 2).
        #expect(abs(boost(s, "c", chrome) - exact * 0.5) < 1e-9)
        #expect(abs(boost(s, "chr", chrome) - exact * 0.5) < 1e-9)
        #expect(abs(boost(s, "chro", chrome) - exact * 0.25) < 1e-9)
        #expect(boost(s, "chrom", chrome) == 0)
        // Not a prefix/extension chain: no carry.
        #expect(boost(s, "cr", chrome) == 0)
        #expect(boost(s, "h", chrome) == 0)
    }

    @Test func carryWorksWhenTypedQueryIsUnknownToTheTrie() {
        // "chx" was never learned and has no trie node, but its prefix "ch" was.
        let s = Env().store
        s.recordPick(query: "ch", itemID: chrome)
        #expect(boost(s, "chx", chrome) > 0)
    }

    @Test func extensionHelpsShorterQuery() {
        let s = Env().store
        s.recordPick(query: "chr", itemID: chrome)
        #expect(boost(s, "ch", chrome) > 0)
        #expect(boost(s, "c", chrome) > 0)
        #expect(boost(s, "c", chrome) < boost(s, "ch", chrome))
    }

    @Test func strongestContributionWinsNotTheSum() {
        let s = Env().store
        s.recordPick(query: "c", itemID: chrome)
        s.recordPick(query: "chr", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        // Exact (1.5 units) beats either carried one; no summing past the cap.
        #expect(abs(boost(s, "ch", chrome) - 1.5 * unit) < 1e-9)
    }

    @Test func carriedBoostNeverDisplacesExactOverride() {
        let s = Env().store
        // "ch" exact override: Chess.
        s.recordPick(query: "ch", itemID: chess)
        s.recordPick(query: "ch", itemID: chess)
        // Neighbours strongly favour Chrome.
        for _ in 0..<20 {
            s.recordPick(query: "c", itemID: chrome)
            s.recordPick(query: "chr", itemID: chrome)
        }
        let r = s.adjusted("ch", [cand(chrome, 500), cand(chess, 1)])
        #expect(r.map(\.id) == [chess, chrome])
        #expect(r[0].isOverride)
    }

    @Test func unicodeDistanceIsInCharactersNotBytes() {
        let s = Env().store
        s.recordPick(query: "éé", itemID: "e.app")
        // "é" is 2 bytes; one character away from "éé".
        #expect(abs(boost(s, "é", "e.app") - 1.5 * unit * 0.5) < 1e-9)
        #expect(abs(boost(s, "ééé", "e.app") - 1.5 * unit * 0.5) < 1e-9)
        #expect(abs(boost(s, "éééé", "e.app") - 1.5 * unit * 0.25) < 1e-9)
    }

    @Test func fanOutIsBounded() {
        var t = LearningTuning()
        t.maxNeighbourQueries = 3
        let s = Env(tuning: t).store
        for c in "abcdefghij" { s.recordPick(query: "c\(c)", itemID: "item-\(c)") }
        let ids = "abcdefghij".map { "item-\($0)" }
        let r = s.adjusted("c", ids.map { cand($0, 0) })
        #expect(r.filter { $0.learnedBoost > 0 }.count == 3)
        // learnedItems agrees with adjust.
        #expect(s.learnedItems(for: "c").boostedIDs.count == 3)
    }

    @Test func distanceZeroDisablesCarry() {
        var t = LearningTuning()
        t.maxNeighbourDistance = 0
        let s = Env(tuning: t).store
        s.recordPick(query: "ch", itemID: chrome)
        #expect(boost(s, "c", chrome) == 0)
        #expect(boost(s, "chr", chrome) == 0)
        #expect(boost(s, "ch", chrome) > 0)
    }
}

@Suite struct UsageFrecency {
    let unit = 8.0

    @Test func halvesEveryThirtyDays() {
        let env = Env()
        env.store.recordPick(query: "", itemID: "a")
        #expect(abs(env.store.usage()[0].score - 1) < 1e-12)
        env.clock.advance(days: 30)
        #expect(abs(env.store.usage()[0].score - 0.5) < 1e-9)
        env.clock.advance(days: 60)
        #expect(abs(env.store.usage()[0].score - 0.125) < 1e-9)
    }

    @Test func decayOverSimulatedMonths() {
        let env = Env()
        let s = env.store
        // "old" used daily for 3 months, then not at all for 6 months.
        for _ in 0..<90 { s.recordPick(query: "", itemID: "old"); env.clock.advance(days: 1) }
        let peak = s.usage().first { $0.itemID == "old" }!.score
        // Daily use converges to 1 / (1 - 2^(-1/30)) ~ 43.8.
        #expect(peak > 35 && peak < 44)
        env.clock.advance(days: 180)
        // "new" used once a week for a month.
        for _ in 0..<4 { s.recordPick(query: "", itemID: "new"); env.clock.advance(days: 7) }
        let old = s.usage().first { $0.itemID == "old" }!.score
        let new = s.usage().first { $0.itemID == "new" }!.score
        #expect(abs(old - peak * pow(0.5, (180.0 + 28) / 30)) < 1e-6)
        #expect(new > old)
        let r = s.adjusted("x", [cand("old", 10), cand("new", 10)])
        #expect(r.map(\.id) == ["new", "old"])
    }

    @Test func storedAsOneValueNotRecomputed() {
        let env = Env()
        env.store.recordPick(query: "", itemID: "a")
        env.clock.advance(days: 30)
        env.store.recordPick(query: "", itemID: "a")
        // 1 * 0.5 + 1
        #expect(abs(env.store.usage()[0].score - 1.5) < 1e-9)
    }

    @Test func backwardsClockNeverInflates() {
        let env = Env()
        env.store.recordPick(query: "", itemID: "a")
        env.clock.advance(days: -400)
        #expect(env.store.usage()[0].score == 1)
        env.store.recordPick(query: "", itemID: "a")
        #expect(env.store.usage()[0].score == 2)
        // Back to the real time: the stored timestamp did not move backwards.
        env.clock.advance(days: 430)
        #expect(abs(env.store.usage()[0].score - 1) < 1e-9)
    }

    @Test func readsDoNotMutate() {
        let env = Env()
        env.store.recordPick(query: "", itemID: "a")
        env.scheduler.runAll()
        let before = env.storage.data
        env.clock.advance(days: 10)
        _ = env.store.usage()
        _ = env.store.adjusted("a", [cand("a", 1)])
        _ = env.store.learnedPicks()
        #expect(!env.store.hasUnsavedChanges)
        #expect(env.scheduler.pending == 0)
        #expect(env.storage.data == before)
    }

    @Test func maximalUsageNeverBeatsAClearlyBetterTextMatch() {
        let env = Env()
        for _ in 0..<10_000 { env.store.recordPick(query: "", itemID: "heavy") }
        let r = env.store.adjusted("x", [cand("heavy", 100), cand("better", 100 + unit)])
        #expect(r.map(\.id) == ["better", "heavy"])
        #expect(r[1].usageBonus < unit * 0.5 + 1e-9)
        #expect(r[1].usageBonus > unit * 0.49)
        // ...but it breaks a near-tie.
        #expect(env.store.ranked("x", [cand("better", 100.1), cand("heavy", 100)]) == ["heavy", "better"])
    }

    @Test func bonusMaxIsClampedBelowOneUnit() {
        var t = LearningTuning()
        t.frecencyBonusMax = 5
        let env = Env(tuning: t)
        for _ in 0..<100_000 { env.store.recordPick(query: "", itemID: "heavy") }
        let r = env.store.adjusted("x", [cand("heavy", 100), cand("better", 100 + unit)])
        #expect(r.map(\.id) == ["better", "heavy"])
    }
}
