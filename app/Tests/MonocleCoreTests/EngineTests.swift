import XCTest
@testable import MonocleCore

final class EngineTests: XCTestCase {
    static let configs: [(String, ScoringConfig)] = [("bench", .bench), ("apps", .apps), ("files", .files)]

    /// The fast scorer (trimmed rows, prefilter, bounded heap) against the plain
    /// DP for every name, under every config.
    func testFastScorerMatchesReferenceOnSyntheticNames() {
        let names = Synthetic.names(4000, seed: 1)
        for (label, config) in Self.configs {
            var engine = MatchEngine(config: config, names: names)
            var hits: [Hit] = []
            for q in Synthetic.queries {
                let matches = engine.query(q, into: &hits)
                let want = ReferenceScorer.ranked(names: names, query: q, config: config)
                XCTAssertEqual(matches, want.count, "\(label) match count for \(q)")
                XCTAssertEqual(hits, Array(want.prefix(MatchEngine.topK)), "\(label) top-K for \(q)")
            }
        }
    }

    /// Hand-computed values from the bench definition (bench/BENCH.md, score A).
    func testBenchConstantsReproduceTheBenchmarkDefinition() {
        // "sa" in "Slack": s at 0 (16 + 10), a at 2 (16 + 0), one skipped byte (-3) = 39.
        XCTAssertEqual(ReferenceScorer.score(name: "Slack", query: "sa", config: .bench), 39)
        // "sa" in "WhatsApp": s at 4 (16), A at 5 (16 + 7 camel), consecutive (+6) = 45.
        XCTAssertEqual(ReferenceScorer.score(name: "WhatsApp", query: "sa", config: .bench), 45)
        // "saf" in "Safari": 26 + (16 + 6) + (16 + 6) = 70.
        XCTAssertEqual(ReferenceScorer.score(name: "Safari", query: "saf", config: .bench), 70)
        // One letter: best single position. "a" in "x a": after a delimiter = 16 + 8.
        XCTAssertEqual(ReferenceScorer.score(name: "x a", query: "a", config: .bench), 24)
        // Gap of three skipped bytes: -(3 + 2).
        XCTAssertEqual(ReferenceScorer.score(name: "abcde", query: "ae", config: .bench), 26 + 16 - 5)
        XCTAssertNil(ReferenceScorer.score(name: "abc", query: "ca", config: .bench))
        var engine = MatchEngine(config: .bench, names: ["Slack", "WhatsApp", "Safari", "x a", "abcde"])
        var hits: [Hit] = []
        XCTAssertEqual(engine.query("sa", into: &hits), 3)
        XCTAssertEqual(hits, [Hit(id: 2, score: 48), Hit(id: 1, score: 45), Hit(id: 0, score: 39)])
    }

    func testBonusClasses() {
        let c = ScoringConfig.apps
        func b(_ name: String) -> [UInt8] { ReferenceScorer.bonuses(Array(name.utf8), config: c) }
        XCTAssertEqual(b("ab"), [c.bonusNameStart, 0])
        XCTAssertEqual(b("a-b_c.d e"), [c.bonusNameStart, 0, c.bonusAfterDelimiter, 0, c.bonusAfterDelimiter, 0,
                                         c.bonusAfterDelimiter, 0, c.bonusAfterDelimiter])
        XCTAssertEqual(b("aB"), [c.bonusNameStart, c.bonusCamel])
        XCTAssertEqual(b("mp3player"), [c.bonusNameStart, 0, c.bonusDigitStart, c.bonusAfterDigit, 0, 0, 0, 0, 0])
        XCTAssertEqual(b("a12"), [c.bonusNameStart, c.bonusDigitStart, 0])
    }

    func testTopKBoundary() {
        // 49, 50 and 51 matching names.
        for n in [49, 50, 51, 300] {
            let names = (0..<n).map { "match \($0)" } + ["other"]
            var engine = MatchEngine(config: .apps, names: names)
            var hits: [Hit] = []
            XCTAssertEqual(engine.query("mat", into: &hits), n)
            XCTAssertEqual(hits.count, min(n, MatchEngine.topK))
            XCTAssertEqual(hits, Array(ReferenceScorer.ranked(names: names, query: "mat", config: .apps).prefix(50)))
            // Equal scores: shorter name first, then the lower id.
            XCTAssertEqual(hits.first?.id, 0)
        }
    }

    func testLongNamesAreClampedTo255Bytes() {
        let long = String(repeating: "a", count: 255) + "z" + String(repeating: "b", count: 50)
        let exact = String(repeating: "a", count: 254) + "z"
        var engine = MatchEngine(config: .files, names: [long, exact])
        var hits: [Hit] = []
        XCTAssertEqual(engine.query("z", into: &hits), 1, "the z past byte 255 is not matched")
        XCTAssertEqual(hits.map(\.id), [1])
        XCTAssertEqual(engine.query("aa", into: &hits), 2)
        XCTAssertEqual(hits, ReferenceScorer.ranked(names: [long, exact], query: "aa", config: .files))
        // A query of exactly 64 bytes is the longest that matches; a longer one matches nothing (and does not trap).
        XCTAssertEqual(engine.query(String(repeating: "a", count: 64), into: &hits), 2)
        XCTAssertEqual(engine.query(String(repeating: "a", count: 200), into: &hits), 0)
    }

    func testEmptyQueryAndEmptyIndex() {
        var engine = MatchEngine(config: .apps)
        var hits = [Hit(id: 9, score: 9)]
        XCTAssertEqual(engine.query("a", into: &hits), 0)
        XCTAssertTrue(hits.isEmpty)
        engine.build(names: ["a", ""])
        XCTAssertEqual(engine.query("", into: &hits), 0)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertEqual(engine.query("a", into: &hits), 1)
    }

    func testAddRemoveRenameKeepIdsAndAgreeWithReference() {
        var names: [String?] = Synthetic.names(600, seed: 7).map { $0 }
        var engine = MatchEngine(config: .files, names: names.map { $0! })
        var rng = SeededRandom(seed: 99)
        var hits: [Hit] = []
        func check(_ label: String, _ engine: inout MatchEngine) {
            for q in ["s", "re", "saf", "x", "notes", "zebra", "qq"] {
                let matches = engine.query(q, into: &hits)
                let want = ReferenceScorer.ranked(names: names, query: q, config: .files)
                XCTAssertEqual(matches, want.count, "\(label): count for \(q)")
                XCTAssertEqual(hits, Array(want.prefix(MatchEngine.topK)), "\(label): order for \(q)")
            }
            XCTAssertEqual(engine.count, names.compactMap { $0 }.count)
        }
        // Remove a third.
        for id in 0..<names.count where rng.below(3) == 0 {
            engine.remove(id)
            names[id] = nil
        }
        engine.remove(0); engine.remove(0)  // removing twice is harmless
        names[0] = nil
        check("after remove", &engine)
        // Rename some of the survivors; ids stay.
        for id in 0..<names.count where names[id] != nil && rng.below(4) == 0 {
            let new = "Zebra QQ \(id).txt"
            engine.rename(id, to: new)
            names[id] = new
        }
        check("after rename", &engine)
        // Adds reuse freed slots, then append.
        let freed = names.indices.filter { names[$0] == nil }.count
        for i in 0..<(freed + 25) {
            let name = "added safari notes \(i)"
            let id = engine.add(name)
            if id < names.count {
                XCTAssertNil(names[id], "a live slot was reused")
                names[id] = name
            } else {
                XCTAssertEqual(id, names.count)
                names.append(name)
            }
        }
        check("after add", &engine)
        // Churn until the arena compacts itself; results must not change.
        for round in 0..<40 {
            for id in 0..<names.count where names[id] != nil {
                let new = "churn \(round) \(id) report"
                engine.rename(id, to: new)
                names[id] = new
            }
        }
        XCTAssertLessThan(engine.wastedBytes, 40 * 600 * 10, "the arena was never compacted")
        check("after churn", &engine)
        engine.compact()
        XCTAssertEqual(engine.wastedBytes, 0)
        check("after explicit compact", &engine)
        engine.rename(-1, to: "x"); engine.remove(1_000_000)  // out of range is ignored
        check("after out-of-range", &engine)
    }
}
