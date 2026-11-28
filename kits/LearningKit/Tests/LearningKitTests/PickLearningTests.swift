import Foundation
import Testing
@testable import LearningKit

let chess = "/System/Applications/Chess.app"
let chrome = "/Applications/Google Chrome.app"
let cheatsheet = "/Users/me/Documents/cheatsheet.pdf"

/// What the engine returns for "ch": Chess is a prefix match (best text score),
/// Google Chrome matches at a word start (2.25 units behind with unit = 8).
func chResults() -> [Candidate] {
    [cand(chess, 100), cand(chrome, 82), cand(cheatsheet, 80, .file)]
}

@Suite struct ChessChromeScenario {

    @Test func theUsersExactScenarioStepByStep() throws {
        let env = Env()
        let s = env.store

        // Step 0: nothing learned. Chess is first on text score alone.
        #expect(s.ranked("ch", chResults()) == [chess, chrome, cheatsheet])

        // Step 1: the user arrows down and picks Google Chrome once.
        s.recordPick(query: "ch", itemID: chrome)
        let after1 = s.adjusted("ch", chResults())
        // Chrome gets a 1.5-unit boost (12 points): closer, but a single pick
        // does not beat a 2.25-unit text lead. Not an override yet.
        #expect(after1.map(\.id) == [chess, chrome, cheatsheet])
        let c1 = try #require(after1.first { $0.id == chrome })
        #expect(abs(c1.learnedBoost - 12) < 1e-9)
        #expect(!c1.isOverride)

        // Step 2: picks Chrome again (twice in a row): Chrome is now the hard
        // override for "ch", ranked first regardless of text score.
        env.clock.advance(seconds: 60)
        s.recordPick(query: "ch", itemID: chrome)
        let after2 = s.adjusted("ch", chResults())
        #expect(after2.map(\.id) == [chrome, chess, cheatsheet])
        #expect(after2[0].isOverride)
        #expect(after2[0].score > after2[1].score)

        // Even if Chess's text score were enormous, Chrome stays first for "ch".
        #expect(s.ranked("ch", [cand(chess, 10_000), cand(chrome, 1)]) == [chrome, chess])

        // Typing "CH " (case, trailing space) is the same query.
        #expect(s.ranked("CH ", chResults()).first == chrome)

        // Step 3: one stray pick of Chess does not take the override away.
        s.recordPick(query: "ch", itemID: chess)
        #expect(s.ranked("ch", chResults()).first == chrome)

        // Step 4: back to Chrome; still Chrome.
        s.recordPick(query: "ch", itemID: chrome)
        #expect(s.ranked("ch", chResults()).first == chrome)

        // Step 5: the user changes habit: Chess twice in a row takes over.
        s.recordPick(query: "ch", itemID: chess)
        #expect(s.ranked("ch", chResults()).first == chrome)
        s.recordPick(query: "ch", itemID: chess)
        let after5 = s.adjusted("ch", chResults())
        #expect(after5.first?.id == chess)
        #expect(after5.first?.isOverride == true)

        // The settings listing shows both learned picks with counts.
        let picks = s.learnedPicks()
        #expect(picks.map(\.itemID) == [chrome, chess])  // both count 3: tie broken by id
        #expect(picks.first { $0.itemID == chrome }?.count == 3)
        #expect(picks.first { $0.itemID == chess }?.count == 3)
        #expect(picks.first { $0.itemID == chess }?.isOverride == true)
    }

    @Test func overrideOnlyAppliesToTheExactQuery() {
        let s = Env().store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        // "chr" is a neighbour: Chrome gets a carried boost, never the override.
        let r = s.adjusted("chr", [cand(chess, 100), cand(chrome, 50)])
        #expect(r.allSatisfy { !$0.isOverride })
        #expect(r.map(\.id) == [chess, chrome])
    }

    @Test func overrideOwnerMissingFromCandidatesIsHarmless() {
        let s = Env().store
        s.recordPick(query: "ch", itemID: chrome)
        s.recordPick(query: "ch", itemID: chrome)
        let r = s.adjusted("ch", [cand(chess, 100), cand(cheatsheet, 90, .file)])
        #expect(r.map(\.id) == [chess, cheatsheet])
        #expect(r.allSatisfy { !$0.isOverride })
        // The adapter can force-include it.
        let learned = s.learnedItems(for: "ch")
        #expect(learned.overrideID == chrome)
        #expect(learned.boostedIDs == [chrome])
    }
}

@Suite struct AntiFlapping {
    let x = "x.app", y = "y.app", z = "z.app"

    func owner(_ s: LearningStore, _ q: String = "q") -> String? { s.learnedItems(for: q).overrideID }

    func run(_ picks: [String]) -> LearningStore {
        let s = Env().store
        for p in picks { s.recordPick(query: "q", itemID: p) }
        return s
    }

    @Test func onePickIsNotAnOverride() { #expect(owner(run([x])) == nil) }
    @Test func twoInARowMakesOwner() { #expect(owner(run([x, x])) == x) }
    @Test func oneDifferentPickKeepsOwner() { #expect(owner(run([x, x, y])) == x) }
    @Test func alternationNeverFlaps() { #expect(owner(run([x, x, y, x, y, x, y, z, y]) ) == x) }
    @Test func twoInARowOfAnotherTakesOver() { #expect(owner(run([x, x, y, y])) == y) }
    @Test func takeOverAndBack() { #expect(owner(run([x, x, y, y, x, x])) == x) }
    @Test func interruptedRunDoesNotCount() { #expect(owner(run([x, y, x, y])) == nil) }
    @Test func runsAcrossAnInterruption() { #expect(owner(run([x, x, y, z, z])) == z) }

    @Test func configurableRunLength() {
        var t = LearningTuning()
        t.overrideRun = 3
        let s = Env(tuning: t).store
        for _ in 0..<2 { s.recordPick(query: "q", itemID: x) }
        #expect(owner(s) == nil)
        s.recordPick(query: "q", itemID: x)
        #expect(owner(s) == x)
        t.overrideRun = 0  // treated as 1
        let s1 = Env(tuning: t).store
        s1.recordPick(query: "q", itemID: y)
        #expect(owner(s1) == y)
    }

    @Test func boostGrowsAndSaturates() {
        let s = Env().store
        var last = 0.0
        var boosts: [Double] = []
        for _ in 0..<40 {
            s.recordPick(query: "q", itemID: x)
            let b = s.adjusted("q", [cand(x, 0)])[0].learnedBoost
            boosts.append(b)
            #expect(b >= last)
            last = b
        }
        #expect(abs(boosts[0] - 1.5 * 8) < 1e-9)
        #expect(abs(boosts[1] - 2.25 * 8) < 1e-9)
        #expect(boosts.last! <= 3 * 8)
        #expect(boosts.last! > 2.99 * 8)
    }

    @Test func boostBeatsSmallTextGapBeforeOverride() {
        // One pick (1.5 units) lifts an item over a rival up to 1.5 units ahead.
        let s = Env().store
        s.recordPick(query: "q", itemID: y)
        #expect(s.ranked("q", [cand(x, 100), cand(y, 90)]) == [y, x])
        #expect(s.ranked("q", [cand(x, 100), cand(y, 80)]) == [x, y])
    }

    @Test func emptyQueryUpdatesUsageOnly() {
        let s = Env().store
        s.recordPick(query: "   ", itemID: x)
        s.recordPick(query: "", itemID: x)
        #expect(s.learnedPicks().isEmpty)
        #expect(s.usage().first?.itemID == x)
        #expect(abs(s.usage().first!.score - 2) < 1e-9)
    }

    @Test func invalidIdsAreIgnored() {
        let s = Env().store
        s.recordPick(query: "q", itemID: "")
        s.recordPick(query: "q", itemID: String(repeating: "a", count: 5_000))
        #expect(s.learnedPicks().isEmpty)
        #expect(s.usage().isEmpty)
        #expect(!s.hasUnsavedChanges)
    }

    @Test func overlongQueryIsNotLearnedButUsageIs() {
        let s = Env().store
        let long = String(repeating: "abc ", count: 20)  // 79 bytes normalised
        s.recordPick(query: long, itemID: x)
        #expect(s.learnedPicks().isEmpty)
        #expect(s.usage().count == 1)
        #expect(s.adjusted(long, [cand(x, 0)])[0].learnedBoost == 0)
    }
}
