import XCTest
@testable import MonocleCore

// REVIEW (correctness lens): adversarial tests added by an independent reviewer.
// Nothing here opens a window, registers a hotkey, or reads a user folder. The only
// file read is bench/data/synth500k.bin (generated names, not the user's) and its
// expected checksums. The defects these tests documented with XCTExpectFailure have
// been fixed and are now asserted outright, including the two about non-ASCII folding in
// testNonASCIIMatchingIsByteExact, which are still open and still expected failures.

// MARK: - An oracle that shares no code with the engine or ReferenceScorer

/// Written from the text of bench/BENCH.md plus the documented launcher extensions
/// (first-character multiplier, letter-after-digit bonus). Exhaustive: tries every
/// alignment, so it cannot share a recurrence mistake with a dynamic programme.
private enum Brute {
    static func cls(_ c: UInt8) -> Int {
        if c >= 65 && c <= 90 { return 0 }                      // UPPER
        if (c >= 97 && c <= 122) || c >= 0x80 { return 1 }      // LOWER (and every byte >= 0x80)
        if c >= 48 && c <= 57 { return 2 }                      // DIGIT
        return 3                                                // DELIM
    }
    static func bonus(_ name: [UInt8], _ i: Int, _ k: ScoringConfig) -> Int {
        if i == 0 { return Int(k.bonusNameStart) }
        let p = cls(name[i - 1]), c = cls(name[i])
        if p == 3 && c != 3 { return Int(k.bonusAfterDelimiter) }
        if p == 1 && c == 0 { return Int(k.bonusCamel) }
        if p != 2 && c == 2 { return Int(k.bonusDigitStart) }
        if p == 2 && (c == 0 || c == 1) { return Int(k.bonusAfterDigit) }
        return 0
    }
    static func lower(_ c: UInt8) -> UInt8 { (c >= 65 && c <= 90) ? c + 32 : c }

    static func score(_ name: [UInt8], _ query: [UInt8], _ k: ScoringConfig) -> Int? {
        guard !query.isEmpty, !name.isEmpty else { return nil }
        var best: Int?
        func go(_ j: Int, _ from: Int, _ prev: Int, _ acc: Int) {
            if j == query.count { if best == nil || acc > best! { best = acc }; return }
            var i = from
            while i < name.count {
                if lower(name[i]) == query[j] {
                    var s = Int(k.matchBase) + bonus(name, i, k) * (j == 0 ? Int(k.firstCharMultiplier) : 1)
                    if j > 0 {
                        let skipped = i - prev - 1
                        s += skipped == 0 ? Int(k.consecutive) : -(Int(k.gapOpen) + Int(k.gapExtend) * (skipped - 1))
                    }
                    go(j + 1, i + 1, i, acc + s)
                }
                i += 1
            }
        }
        go(0, 0, -1, 0)
        return best
    }
}

final class ReviewCorrectnessEngineTests: XCTestCase {
    static let configs: [(String, ScoringConfig)] = [("bench", .bench), ("apps", .apps), ("files", .files)]

    /// The engine under the bench constants must reproduce the checksums the Python
    /// reference wrote for the 500,000-name synthetic corpus (bench/BENCH.md, "Top-K and checksum").
    func testBenchConstantsReproduceThePublishedChecksumsOnTheSyntheticCorpus() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = app.deletingLastPathComponent().appendingPathComponent("bench/data")
        let bin = data.appendingPathComponent("synth500k.bin"), expected = data.appendingPathComponent("expected_synth500k.jsonl")
        guard let blob = try? Data(contentsOf: bin), let lines = try? String(contentsOf: expected, encoding: .utf8) else {
            throw XCTSkip("bench/data/synth500k.bin or its expected file is not present")
        }
        let bytes = [UInt8](blob)
        func u32(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24 }
        let count = u32(0), base = 4 + 4 * (count + 1)
        var names: [String] = []
        names.reserveCapacity(count)
        var notRoundTripped = 0
        for i in 0..<count {
            let s = base + u32(4 + 4 * i), e = base + u32(4 + 4 * (i + 1))
            let name = String(decoding: bytes[s..<e], as: UTF8.self)
            if name.utf8.count != e - s { notRoundTripped += 1 }
            names.append(name)
        }
        XCTAssertEqual(notRoundTripped, 0, "corpus names that are not valid UTF-8 cannot be fed through [String]")
        var engine = MatchEngine(config: .bench, names: names)
        var hits: [Hit] = []
        var checked = 0
        for line in lines.split(separator: "\n") {
            guard let obj = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["variant"] as? String == "best", let q = obj["query"] as? String,
                  let wantMatches = obj["matches"] as? Int, let wantSum = obj["checksum"] as? String else { continue }
            let matches = engine.query(q, into: &hits)
            var x: UInt64 = 0xcbf2_9ce4_8422_2325
            func mix(_ v: UInt32) { var v = v; for _ in 0..<4 { x = (x ^ UInt64(v & 0xff)) &* 0x100_0000_01b3; v >>= 8 } }
            mix(UInt32(matches))
            for h in hits { mix(UInt32(h.id)); mix(UInt32(bitPattern: h.score)) }
            XCTAssertEqual(matches, wantMatches, "match count for \(q)")
            XCTAssertEqual(String(format: "%016llx", x), wantSum, "checksum for \(q)")
            checked += 1
        }
        XCTAssertEqual(checked, 19, "every query of bench/data/queries.txt")
    }

    /// Engine against the exhaustive oracle, all three configs, on short names built
    /// from a tiny alphabet (so letters repeat and several alignments compete).
    func testEngineAgreesWithExhaustiveOracleUnderEveryConfig() {
        let alphabet: [[UInt8]] = [[97], [65], [98], [66], [115], [83], [49], [50], [32], [45], [95], [46], [0xC3, 0xA9]]
        let queryAlphabet: [UInt8] = [97, 98, 115, 49, 50, 32, 46, 45]
        var rng = SeededRandom(seed: 4242)
        var compared = 0
        for round in 0..<60 {
            var names: [String] = []
            for _ in 0..<40 {
                var b: [UInt8] = []
                for _ in 0..<(1 + rng.below(13)) { b += alphabet[rng.below(alphabet.count)] }
                names.append(String(decoding: b, as: UTF8.self))
            }
            for (label, config) in Self.configs {
                var engine = MatchEngine(config: config, names: names)
                var hits: [Hit] = []
                for _ in 0..<12 {
                    let q = (0..<(1 + rng.below(4))).map { _ in queryAlphabet[rng.below(queryAlphabet.count)] }
                    let text = String(decoding: q, as: UTF8.self)
                    let matches = engine.query(text, into: &hits)
                    var got: [Int: Int] = [:]
                    for h in hits { got[h.id] = Int(h.score) }
                    var want = 0
                    for (id, name) in names.enumerated() {
                        // The launcher configs match an accented letter as the plain one: the only
                        // non-ASCII character of this alphabet is é (C3 A9), which is e (65) to
                        // them. The bench config compares the bytes as they are.
                        var bytes = Array(name.utf8)
                        if config.foldsAccents {
                            var folded: [UInt8] = []
                            var i = 0
                            while i < bytes.count {
                                if bytes[i] == 0xC3, i + 1 < bytes.count, bytes[i + 1] == 0xA9 { folded.append(101); i += 2 } else { folded.append(bytes[i]); i += 1 }
                            }
                            bytes = folded
                        }
                        let s = Brute.score(bytes, q, config)
                        if s != nil { want += 1 }
                        XCTAssertEqual(got[id], s, "\(label) round \(round): bytes \(Array(name.utf8)) query \(q)")
                        // The builder's own reference must agree with the oracle too, since other tests lean on it.
                        XCTAssertEqual(ReferenceScorer.score(name: name, query: text, config: config).map(Int.init), s,
                                       "\(label) reference scorer: bytes \(Array(name.utf8)) query \(q)")
                        compared += 1
                    }
                    XCTAssertEqual(matches, want)
                }
            }
        }
        XCTAssertGreaterThan(compared, 80_000)
    }

    /// Shapes the trimmed rows could get wrong: 255-byte names, the last query byte
    /// only at the final byte, long gaps (negative scores), 64-byte queries, repeats.
    func testNastyShapesAgainstTheReference() {
        let x253 = String(repeating: "x", count: 253)
        var names: [String] = [
            "a" + x253 + "b",                                   // gap of 253: a negative score
            String(repeating: "x", count: 254) + "b",           // only match is the very last byte
            String(repeating: "a", count: 255),
            String(repeating: "a", count: 64),
            String(repeating: "a", count: 63),
            String(repeating: "ab", count: 127) + "a",
            String(repeating: "a b", count: 85),
            "b" + String(repeating: "a", count: 254),
            String(repeating: "x", count: 255) + "b",           // the b is byte 256: clamped away
            "ab", "a b", "a-b", "aB", "ba", "b", "a",
            String(repeating: "é", count: 127) + "b",           // 254 bytes of non-ASCII then b
        ]
        var rng = SeededRandom(seed: 77)
        let letters = Array("abAB12 -_.x".utf8)
        for _ in 0..<300 {
            let n = 180 + rng.below(110)                        // some are over 255 bytes
            names.append(String(decoding: (0..<n).map { _ in letters[rng.below(letters.count)] }, as: UTF8.self))
        }
        let queries = ["a", "b", "ab", "ba", "aa", "abab", "a b", "b.a", "x", "12", "ab12", String(repeating: "a", count: 64),
                       String(repeating: "ab", count: 32), String(repeating: "a", count: 63) + "b", "abababab", "-_."]
        for (label, config) in Self.configs {
            var engine = MatchEngine(config: config, names: names)
            var hits: [Hit] = []
            for q in queries {
                let matches = engine.query(q, into: &hits)
                let want = ReferenceScorer.ranked(names: names, query: q, config: config)
                XCTAssertEqual(matches, want.count, "\(label) count for a \(q.utf8.count)-byte query")
                XCTAssertEqual(hits, Array(want.prefix(MatchEngine.topK)), "\(label) order for a \(q.utf8.count)-byte query")
            }
            // Negative scores exist and still sort below every positive one.
            _ = engine.query("ab", into: &hits)
            XCTAssertEqual(hits.map(\.score), hits.map(\.score).sorted(by: >))
            XCTAssertLessThan(ReferenceScorer.score(name: names[0], query: "ab", config: config)!, 0)
        }
    }

    // MARK: Matching behaviour a launcher user would trip over

    /// Names and queries with non-ASCII characters meet in one form (`MatchEngine.searchKey`):
    /// one normalisation, accents removed, letters lowercased. Typed plain or with its accent,
    /// in either case, precomposed or decomposed, a text finds the name; so does a name stored
    /// either way. (This was byte-exact, and both cases below were expected failures.)
    func testAccentsCaseAndNormalFormDoNotMatterWhenMatching() {
        let decomposed = "Cafe\u{301} Menu"       // "é" as e + combining acute (how many file names are stored)
        let precomposed = "Caf\u{E9} Menu"
        let names = [decomposed, precomposed, "\u{C9}cole", "Ecole Normale", "E\u{301}cole de Musique", "Echo", "Zo\u{EB} Notes",
                     "\u{391}\u{3B8}\u{3AE}\u{3BD}\u{3B1}", "Smørrebrød", "Plain"]
        // The benchmark's own constants keep the benchmark's rule: bytes as they are.
        var exact = MatchEngine(config: .bench, names: names)
        var exactHits: [Hit] = []
        XCTAssertFalse(ScoringConfig.bench.foldsAccents)
        XCTAssertEqual(exact.query("caf\u{E9}", into: &exactHits), 1)
        XCTAssertEqual(exact.query("\u{E9}cole", into: &exactHits), 0)
        XCTAssertEqual(exact.query("ecole", into: &exactHits), 2, "Ecole Normale, and E + combining acute + cole as a subsequence")
        for (label, config) in EngineTests.configs where config.foldsAccents {
            var engine = MatchEngine(config: config, names: names)
            var hits: [Hit] = []
            func found(_ query: String) -> [String] {
                _ = engine.query(query, into: &hits)
                return hits.map { names[$0.id] }.sorted()
            }
            XCTAssertEqual(engine.query("caf", into: &hits), 2, label)
            // A typed precomposed é finds the name stored decomposed, and the other way round.
            XCTAssertEqual(engine.query("caf\u{E9}", into: &hits), 2, label)
            XCTAssertEqual(engine.query("cafe\u{301}", into: &hits), 2, label)
            XCTAssertEqual(engine.query("cafe", into: &hits), 2, "\(label): the plain letter finds the accented one")
            // é, É and e all find École, however it is stored, and whatever else starts with e.
            let ecoles = ["E\u{301}cole de Musique", "Ecole Normale", "\u{C9}cole"].sorted()
            for query in ["\u{E9}cole", "\u{C9}cole", "ecole", "ECOLE", "e\u{301}cole", "E\u{301}COLE"] {
                XCTAssertEqual(found(query), ecoles, "\(label): \(query.unicodeScalars.map { String($0.value, radix: 16) })")
            }
            XCTAssertTrue(found("e").contains("\u{C9}cole") && found("e").contains("Echo"))
            XCTAssertTrue(found("\u{E9}").contains("\u{C9}cole") && found("\u{E9}").contains("Echo"), "é is e to the matcher")
            XCTAssertEqual(found("zoe"), ["Zo\u{EB} Notes"])
            XCTAssertEqual(found("smorrebrod"), ["Smørrebrød"], "ø has no decomposition; it is still an o to someone typing")
            // Other scripts: case is folded, the letters themselves are not touched.
            XCTAssertEqual(found("\u{3B1}\u{3B8}"), ["\u{391}\u{3B8}\u{3AE}\u{3BD}\u{3B1}"], "a lowercase alpha finds the capital")
            XCTAssertEqual(found("\u{3B7}"), ["\u{391}\u{3B8}\u{3AE}\u{3BD}\u{3B1}"], "eta without its tonos finds eta with it")
            // The accented capital at a name start counts as the capital it is: École ranks with Ecole.
            _ = engine.query("ec", into: &hits)
            let scores = Dictionary(uniqueKeysWithValues: hits.map { (names[$0.id], $0.score) })
            XCTAssertEqual(scores["\u{C9}cole"], scores["Ecole Normale"], label)
            XCTAssertEqual(scores["\u{C9}cole"], scores["Echo"], label)
            // The fast scorer and the plain reference agree on all of it.
            for query in ["e", "\u{E9}", "\u{C9}c", "cafe", "caf\u{E9} m", "\u{3B1}", "zo\u{EB}", "ø", "o", "plain", "\u{E9}\u{E9}"] {
                let want = ReferenceScorer.ranked(names: names, query: query, config: config)
                XCTAssertEqual(engine.query(query, into: &hits), want.count, "\(label) count")
                XCTAssertEqual(hits, want, "\(label) order")
                for id in names.indices {
                    XCTAssertEqual(engine.score(query, slot: id), ReferenceScorer.score(name: names[id], query: query, config: config))
                }
            }
            // Incremental updates go through the same key.
            let slot = engine.add("Re\u{301}sume\u{301}.pdf", priority: 0)
            XCTAssertEqual(engine.query("resume", into: &hits), 1, label)
            XCTAssertEqual(hits.first?.id, slot)
            engine.rename(slot, to: "R\u{E9}sum\u{E9} v2.pdf")
            XCTAssertEqual(engine.query("re\u{301}sume\u{301} v2", into: &hits), 1, label)
        }
    }

    /// The search key itself: what it changes and what it leaves alone.
    func testSearchKey() {
        XCTAssertEqual(MatchEngine.searchKey("E\u{301}cole"), "Ecole")
        XCTAssertEqual(MatchEngine.searchKey("\u{C9}cole"), "Ecole")
        XCTAssertEqual(MatchEngine.searchKey("na\u{EF}ve Ångström"), "naive Angstrom")
        XCTAssertEqual(MatchEngine.searchKey("Łódź"), "Lodz")
        XCTAssertEqual(MatchEngine.searchKey("plain ASCII 123"), "plain ASCII 123")
        // Marks that are part of the letter stay: a voiced kana (precomposed or not) comes out composed.
        XCTAssertEqual(MatchEngine.searchKey("\u{304B}\u{3099}"), "\u{304C}")
        XCTAssertEqual(MatchEngine.searchKey("\u{304C}"), "\u{304C}")
        XCTAssertEqual(MatchEngine.searchKey("\u{D55C}\u{AE00}"), "\u{D55C}\u{AE00}", "Hangul syllables come back composed")
        // An emoji sequence is not taken apart.
        XCTAssertEqual(MatchEngine.searchKey("\u{1F44D}\u{1F3FD}"), "\u{1F44D}\u{1F3FD}")
        // The query limit counts the bytes of the key: 64 accented letters are 64 bytes, not 128.
        var engine = MatchEngine(config: .files, names: [String(repeating: "e", count: 70)])
        var hits: [Hit] = []
        XCTAssertEqual(engine.query(String(repeating: "\u{E9}", count: 64), into: &hits), 1)
        XCTAssertEqual(engine.query(String(repeating: "\u{E9}", count: 65), into: &hits), 0)
    }

    /// Fixed where the text enters: the router hands providers the text without leading or trailing
    /// whitespace. The engine itself stays byte-exact (a space inside a query must match a space).
    @MainActor
    func testStrayWhitespaceDoesNotKillEveryMatch() {
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: fixtureApps)
        let pipeline = QueryPipeline(providers: [apps])
        XCTAssertEqual(pipeline.setQuery("chess").map(\.item.title), ["Chess"])
        XCTAssertEqual(pipeline.setQuery("chess ").map(\.item.title), ["Chess"])
        XCTAssertEqual(pipeline.setQuery(" chess").map(\.item.title), ["Chess"])
        XCTAssertEqual(apps.queries.last?.raw, " chess", "raw keeps what was typed")
        XCTAssertEqual(apps.queries.last?.text, "chess")
        XCTAssertEqual(pipeline.setQuery("system set").first?.item.title, "System Settings", "a space inside still matches a space")
        XCTAssertTrue(pipeline.setQuery("   ").isEmpty)
        var engine = MatchEngine(config: .apps, names: fixtureApps)
        var hits: [Hit] = []
        XCTAssertEqual(engine.query("chess ", into: &hits), 0, "the engine does not trim: its queries are exact bytes")
    }

    /// A query longer than 64 bytes matches nothing (it used to be cut and matched on its first 64 bytes).
    func testOverlongQueryMatchesNothing() {
        let sixtyFour = String(repeating: "a", count: 64)
        var engine = MatchEngine(config: .files, names: [sixtyFour, sixtyFour + "z"])
        var hits: [Hit] = []
        XCTAssertEqual(engine.query(sixtyFour, into: &hits), 2)
        XCTAssertEqual(engine.query(sixtyFour + "z", into: &hits), 0)
        XCTAssertTrue(hits.isEmpty)
        XCTAssertNil(ReferenceScorer.score(name: sixtyFour + "z", query: sixtyFour + "z", config: .files))
    }
}

// MARK: - Viewport, pipeline, recorder

final class ReviewCorrectnessViewportTests: XCTestCase {
    /// Random walks: after every operation the window is in range, the selection is
    /// on screen, the indicator is inside its track and Command-digit maps to top + n - 1.
    func testInvariantsHoldUnderRandomOperations() {
        var rng = SeededRandom(seed: 31337)
        for _ in 0..<400 {
            var v = ListViewport(visibleRows: 1 + rng.below(12))
            v.reset(count: rng.below(60))
            for step in 0..<200 {
                switch rng.below(10) {
                case 0: v.move(by: 1)
                case 1: v.move(by: -1)
                case 2: v.page(by: rng.below(2) == 0 ? 1 : -1)
                case 3: v.scroll(byRows: rng.below(9) - 4)
                case 4: v.setCount(rng.below(60))                 // late results, or the list shrinking under the selection
                case 5: v.select(rng.below(70) - 5)
                case 6: v.selectVisible(rng.below(60))
                case 7: v.setVisibleRows(1 + rng.below(12))
                case 8: v.moveToEnd()
                default: v.moveToStart()
                }
                let label = "step \(step): count \(v.count) rows \(v.visibleRows) top \(v.top) selected \(v.selected)"
                XCTAssertGreaterThanOrEqual(v.top, 0, label)
                XCTAssertLessThanOrEqual(v.top, v.maxTop, label)
                if v.count == 0 {
                    XCTAssertEqual(v.selected, 0, label)
                    XCTAssertNil(v.index(forSlot: 0), label)
                } else {
                    XCTAssertTrue((0..<v.count).contains(v.selected), label)
                    XCTAssertTrue(v.visibleRange.contains(v.selected), "selection off screen at " + label)
                    XCTAssertEqual(v.visibleRange.count, min(v.count, v.visibleRows), label)
                    XCTAssertLessThanOrEqual(v.visibleRange.upperBound, v.count, label)
                    for n in 1...9 {
                        let index = v.index(forSlot: n - 1)
                        XCTAssertEqual(index, n <= v.shownRows ? v.top + n - 1 : nil, label)
                    }
                }
                if let ind = v.indicator {
                    XCTAssertGreaterThanOrEqual(ind.start, 0, label)
                    XCTAssertLessThanOrEqual(ind.start + ind.length, 1.000001, label)
                } else {
                    XCTAssertLessThanOrEqual(v.count, v.visibleRows, label)
                }
            }
        }
    }
}

@MainActor
final class ReviewCorrectnessPipelineTests: XCTestCase {
    /// A ranker that only BOOSTS (SPEC 13: "before that it gets a growing boost").
    final class BoostOnly: Ranker {
        var boosted: [String: [ItemID: Int32]] = [:]
        func learnedItemIDs(for query: Query) -> [ItemID] { Array((boosted[query.raw] ?? [:]).keys) }
        func rerank(query: Query, candidates: inout [Candidate]) {
            guard let b = boosted[query.raw] else { return }
            for i in candidates.indices { if let add = b[candidates[i].item.id] { candidates[i].score += add } }
        }
        func recordPick(_ event: PickEvent) {}
        func forget(itemID: ItemID, query: String?) {}
        func hasMemory(of itemID: ItemID, query: String) -> Bool { false }
    }

    /// The hook brings a learned item back when the provider's top 50 cut it off, WITH its text
    /// score (Provider.candidate(for:query:)), so a boost places it where it belongs.
    func testABoostedItemOutsideTheTopFiftyKeepsItsTextScore() {
        let names = (0..<60).map { "C\($0)" } + ["Zed Catalog"]
        let apps = FakeIndexProvider(id: "apps", kind: .app, config: .apps, names: names)
        let ranker = BoostOnly()
        let pipeline = QueryPipeline(providers: [apps], ranker: ranker)
        let target = apps.makeItem("Zed Catalog")
        // Text scores: every "C<n>" is 40 (name start), "Zed Catalog" is 36 (word start). Boost of 5 -> 41: first.
        XCTAssertEqual(ReferenceScorer.score(name: "C7", query: "c", config: .apps), 40)
        XCTAssertEqual(ReferenceScorer.score(name: "Zed Catalog", query: "c", config: .apps), 36)
        ranker.boosted["c"] = [target.id: 5]
        let rows = pipeline.setQuery("c")
        XCTAssertEqual(rows.first?.item, target)
        XCTAssertEqual(rows.first?.score, 41, "its text score of 36 plus the boost of 5")
        XCTAssertEqual(rows.count, 50)
    }

    /// `record` used to copy the whole per-kind history (up to 2000 samples) on every call.
    func testRecorderCostAtCapacityIsLinearInTheHistory() {
        let recorder = LatencyRecorder()
        let ms = ["event_to_dispatch": 0.1, "dispatch_to_text_change": 0.2, "engine": 0.1, "rows": 0.3, "display": 1.0,
                  "commit": 0.4, "total": 2.1]
        func time(_ n: Int) -> Double {
            let t0 = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<n { recorder.record(kind: "key", ms: ms, queryLength: 2, resultCount: 9) }
            return Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(n) / 1000
        }
        let early = time(50)                                     // history of 0..50 samples
        for _ in 0..<(LatencyRecorder.capacityPerKind) { recorder.record(kind: "key", ms: ms) }
        let full = time(200)                                     // history at capacity (2000)
        print(String(format: "REVIEW recorder: %.1f us per record with a short history, %.1f us at capacity (no log attached)",
                     early, full))
        XCTAssertEqual(recorder.samples["key"]?.count, LatencyRecorder.capacityPerKind)
        // The history is appended to in place and trimmed in blocks: a full history costs about what an empty one
        // does (it used to be 15-17 us against 0.4-0.7). The bound is loose on purpose: other builds may be running.
        XCTAssertLessThan(full, max(early * 6, 8))
    }

    /// A chord cannot be made invalid after construction: its fields have no public setter
    /// (`chord.modifiers = 0` no longer compiles), so the checked constructor and decoding are the only ways in.
    func testAChordCanOnlyBeMadeThroughValidation() throws {
        let chord = HotkeyChord.optionSpace
        XCTAssertEqual(chord.modifiers, HotkeyChord.option)
        XCTAssertEqual(chord.keyCode, HotkeyChord.spaceKeyCode)
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: 0), .failure(.noPrimaryModifier(0)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 4_000_000, modifiers: 2048), .failure(.keyCodeOutOfRange(4_000_000)))
        XCTAssertThrowsError(try JSONDecoder().decode(HotkeyChord.self, from: Data(#"{"keyCode":49,"modifiers":0}"#.utf8)))
        XCTAssertEqual(try JSONDecoder().decode(HotkeyChord.self, from: JSONEncoder().encode(chord)), chord)
    }
}

// MARK: - Speed of the port and of the pipeline around it (meaningful in a release build only)

/// Prebuilt items, like AppsProvider: nothing but the candidates is created per keystroke.
@MainActor
private final class LeanProvider: Provider {
    let id: ProviderID
    var engine: MatchEngine
    let items: [Item]
    var hits: [Hit] = []
    init(id: ProviderID, kind: ItemKind, config: ScoringConfig, names: [String]) {
        self.id = id
        engine = MatchEngine(config: config, names: names)
        items = names.enumerated().map { i, n in
            Item(id: ItemID(provider: id, key: "/fixture/folder/\(i)/\(n)"), kind: kind, title: n, subtitle: "/fixture/folder/\(i)/\(n)",
                 icon: .fileIcon(path: "/fixture/folder/\(i)/\(n)"), payload: .file(URL(fileURLWithPath: "/fixture/folder/\(i)/\(n)")))
        }
    }
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits { results.append(Candidate(item: items[h.id], score: h.score)) }
    }
}

@MainActor
final class ReviewCorrectnessSpeedTests: XCTestCase {
    /// The first 56,636 names of the synthetic bench corpus: the size of the real corpus in SPEC 12.
    func corpus() throws -> [String] {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bin = app.deletingLastPathComponent().appendingPathComponent("bench/data/synth500k.bin")
        guard let blob = try? Data(contentsOf: bin) else { throw XCTSkip("bench/data/synth500k.bin is not present") }
        let bytes = [UInt8](blob)
        func u32(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24 }
        let count = u32(0), base = 4 + 4 * (count + 1)
        return (0..<min(count, 56_636)).map { i in
            String(decoding: bytes[(base + u32(4 + 4 * i))..<(base + u32(4 + 4 * (i + 1)))], as: UTF8.self)
        }
    }

    func stats(_ v: [Double]) -> (med: Double, p99: Double, max: Double) {
        let t = v.sorted()
        return (t[t.count / 2], t[min(t.count - 1, Int((0.99 * Double(t.count)).rounded(.up)) - 1)], t[t.count - 1])
    }

    func testEngineAndPipelineTimeOnACorpusOfRealSize() throws {
        #if DEBUG
        let runs = 5, build = "DEBUG build: numbers are not meaningful"
        #else
        let runs = 200, build = "release build"
        #endif
        let names = try corpus()
        let queries = ["e", "a", "s", "re", "ps", "do", "in", "rep", "inv", "img", "doc", "repo", "photo", "screen", "readme"]
        var engine = MatchEngine(config: .files, names: names)
        var hits: [Hit] = []
        print("REVIEW speed (\(build)), \(names.count) names, files config, \(runs) runs per query, microseconds")
        var worstEngineP99 = 0.0, worstEngineMed = 0.0
        for q in queries {
            for _ in 0..<3 { _ = engine.query(q, into: &hits) }
            var t: [Double] = []
            for _ in 0..<runs {
                let t0 = DispatchTime.now().uptimeNanoseconds
                _ = engine.query(q, into: &hits)
                t.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000)
            }
            let s = stats(t)
            worstEngineP99 = max(worstEngineP99, s.p99); worstEngineMed = max(worstEngineMed, s.med)
            print(String(format: "REVIEW speed engine  %-7@ med %7.1f  p99 %7.1f  max %7.1f", q as NSString, s.med, s.p99, s.max))
        }
        var benchEngine = MatchEngine(config: .bench, names: names)
        for q in ["e", "a", "s", "re"] {
            for _ in 0..<3 { _ = benchEngine.query(q, into: &hits) }
            var t: [Double] = []
            for _ in 0..<runs {
                let t0 = DispatchTime.now().uptimeNanoseconds
                _ = benchEngine.query(q, into: &hits)
                t.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1000)
            }
            let s = stats(t)
            print(String(format: "REVIEW speed engine(bench constants) %-4@ med %7.1f  p99 %7.1f", q as NSString, s.med, s.p99))
        }
        // The whole keystroke path of the pipeline: an apps-sized provider plus a files-sized one, both synchronous.
        let apps = LeanProvider(id: "apps", kind: .app, config: .apps, names: Array(names.prefix(205)))
        let files = LeanProvider(id: "files", kind: .file, config: .files, names: names)
        let pipeline = QueryPipeline(providers: [apps, files])
        var worstOverhead = 0.0
        for q in queries {
            for _ in 0..<3 { pipeline.setQuery(q) }
            var total: [Double] = [], overhead: [Double] = []
            for _ in 0..<runs {
                pipeline.setQuery(q)
                total.append(pipeline.lastTotalSeconds * 1e6)
                overhead.append((pipeline.lastTotalSeconds - pipeline.lastProviderSeconds) * 1e6)
            }
            let s = stats(total), o = stats(overhead)
            worstOverhead = max(worstOverhead, o.med)
            print(String(format: "REVIEW speed pipeline %-7@ total med %7.1f p99 %7.1f | outside providers (dedupe, rank, sort, copy) med %6.1f p99 %6.1f",
                         q as NSString, s.med, s.p99, o.med, o.p99))
        }
        print(String(format: "REVIEW speed summary: worst engine median %.1f us, worst engine p99 %.1f us, worst pipeline overhead median %.1f us",
                     worstEngineMed, worstEngineP99, worstOverhead))
        #if !DEBUG
        // Synthetic names are heavier than real ones (bench: 500k synthetic "re" = 14.6-15.3 ms, i.e. 1.66-1.73 ms
        // per 56,636), so SPEC 12's 1 ms / 2 ms figures do not apply to this slice. Only a gross regression fails.
        XCTAssertLessThan(worstEngineMed, 4000, "the port is far slower than the benchmark it came from")
        XCTAssertLessThan(worstOverhead, 500, "dedupe + rank + sort around the providers")
        #endif
    }
}

// MARK: - Settings file

@MainActor
final class ReviewCorrectnessSettingsTests: XCTestCase {
    /// In this build "Settings..." reveals settings.json for hand editing. An edit made while the app
    /// runs is read before the next change is saved (and each time the status menu opens).
    func testAHandEditOfTheSettingsFileSurvivesTheNextSave() throws {
        let storage = StorageRoot(url: makeTempDir("monocle-review"))
        defer { try? FileManager.default.removeItem(at: storage.url) }
        let store = SettingsStore(storage: storage)
        XCTAssertTrue(store.save())                                   // what "Settings..." does before revealing the file
        // The user edits the revealed file.
        var json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: storage.settingsFile)) as? [String: Any])
        json["visibleRowCount"] = 12
        try JSONSerialization.data(withJSONObject: json).write(to: storage.settingsFile)
        // Later: "Settings..." again, or a theme picked from the menu.
        store.update { $0.themeName = "Monocle" }
        let after = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: storage.settingsFile)) as? [String: Any])
        XCTAssertEqual(after["visibleRowCount"] as? Int, 12, "the hand edit was read before the change was saved")
        XCTAssertEqual(after["themeName"] as? String, "Monocle")
        XCTAssertEqual(store.settings.visibleRowCount, 12)
    }
}
