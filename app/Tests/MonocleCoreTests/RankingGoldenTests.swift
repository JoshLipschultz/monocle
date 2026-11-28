import XCTest
@testable import MonocleCore

/// What a launcher should rank first, pinned down as tests. Names are fixtures, not this Mac's apps.
final class RankingGoldenTests: XCTestCase {
    func order(_ query: String, _ names: [String], _ config: ScoringConfig) -> [String] {
        var engine = MatchEngine(config: config, names: names)
        var hits: [Hit] = []
        _ = engine.query(query, into: &hits)
        return hits.map { names[$0.id] }
    }
    func apps(_ query: String) -> [String] { order(query, fixtureApps, .apps) }

    func testSaPutsSafariFirstAndSlackAheadOfWhatsApp() {
        let r = apps("sa")
        XCTAssertEqual(r.first, "Safari")
        let slack = r.firstIndex(of: "Slack"), whatsapp = r.firstIndex(of: "WhatsApp")
        XCTAssertNotNil(slack)
        XCTAssertNotNil(whatsapp)
        XCTAssertLessThan(slack!, whatsapp!, "a prefix/word-start match must not lose to a mid-word camel match")
        XCTAssertEqual(Array(r.prefix(2)), ["Safari", "Slack"])
    }

    /// The benchmark's own constants get this wrong, which is why the launcher tuning exists.
    func testBenchConstantsRankWhatsAppAboveSlack() {
        let r = order("sa", fixtureApps, .bench)
        XCTAssertLessThan(r.firstIndex(of: "WhatsApp")!, r.firstIndex(of: "Slack")!)
    }

    /// `ScoreScale` is for providers without an engine: its two numbers must be the engine's own,
    /// for every query length and both tunings, or their rows would not tie where they should.
    func testScoreScaleIsTheEnginesOwnNumbers() {
        let word = "lightroomexportpresetmanagerforphotographs"
        for config in [ScoringConfig.apps, .files] {
            var engine = MatchEngine(config: config, names: [word, "Adobe " + word, "Adobe Photo " + word, "xx-" + word])
            for n in 1...word.count {
                let typed = String(word.prefix(n))
                XCTAssertEqual(engine.score(typed, slot: 0), ScoreScale.prefixMatch(queryLength: n, config: config), "prefix, \(n)")
                for slot in 1...3 {
                    XCTAssertEqual(engine.score(typed, slot: slot), ScoreScale.wordStartMatch(queryLength: n, config: config),
                                   "later word start, \(n), slot \(slot): no penalty for what comes before the word")
                }
                XCTAssertLessThan(ScoreScale.wordStartMatch(queryLength: n, config: config), ScoreScale.prefixMatch(queryLength: n, config: config))
                XCTAssertLessThan(ScoreScale.weakMatch(queryLength: n), ScoreScale.wordStartMatch(queryLength: n) - 1)
            }
        }
    }

    func testPrefixBeatsMidWord() {
        XCTAssertEqual(apps("me").first, "Messages")
        XCTAssertLessThan(apps("me").firstIndex(of: "Messages")!, apps("me").firstIndex(of: "FaceTime")!)
        XCTAssertEqual(apps("term").first, "Terminal")
        XCTAssertEqual(apps("xc").first, "Xcode")
        XCTAssertEqual(apps("no").first, "Notes")
        XCTAssertEqual(apps("saf"), ["Safari"])
    }

    func testInitialsFindMultiWordNames() {
        XCTAssertEqual(apps("gc").first, "Google Chrome")
        XCTAssertEqual(apps("vsc").first, "Visual Studio Code")
        XCTAssertEqual(apps("as").first, "App Store")
        XCTAssertEqual(apps("ss").first, "System Settings")
    }

    /// The text score alone puts Chess first for "ch"; Google Chrome is second.
    /// Promoting Chrome after the user keeps picking it is the ranker's job (see RankerHookTests).
    func testChIsChessThenChromeBeforeAnyLearning() {
        XCTAssertEqual(Array(apps("ch").prefix(2)), ["Chess", "Google Chrome"])
    }

    func testSubsequenceStillFindsPhotoshop() {
        XCTAssertTrue(apps("ps").contains("Adobe Photoshop 2026"))
        XCTAssertEqual(apps("photo").first, "Adobe Photoshop 2026")
    }

    func testCaseOfTheQueryDoesNotMatter() {
        XCTAssertEqual(apps("SA"), apps("sa"))
        XCTAssertEqual(apps("Gc"), apps("gc"))
    }

    func testFileSeparatorsAndDigitsAreWordBreaks() {
        let files = ["fabulous.txt", "foo_bar.txt", "foo-bar.md", "foo.bar", "report.pdf", "prep notes.txt",
                     "Screen Recording prep.mov", "vivid2.txt", "notes v2.txt", "mp3player.c", "IMG_2041.jpg", "img2go.png"]
        func f(_ q: String) -> [String] { order(q, files, .files) }
        let fb = f("fb")
        for sep in ["foo_bar.txt", "foo-bar.md", "foo.bar"] {
            XCTAssertLessThan(fb.firstIndex(of: sep)!, fb.firstIndex(of: "fabulous.txt")!, "\(sep) should beat a mid-word match")
        }
        XCTAssertEqual(f("rep").first, "report.pdf")
        XCTAssertEqual(f("v2").first, "notes v2.txt")
        XCTAssertEqual(f("2041").first, "IMG_2041.jpg")
        // A letter straight after a digit counts as a word start.
        XCTAssertEqual(f("3p").first, "mp3player.c")
        XCTAssertEqual(f("2g").first, "img2go.png")
        // The extension is a word too.
        XCTAssertEqual(f("pdf").first, "report.pdf")
    }

    func testAnAppNeverLosesToAFileWithTheSameName() {
        for name in fixtureApps + ["foo_bar", "IMG2041", "a.b-c_d"] {
            for q in ["s", "a", "sa", "ch", "no", "fb", "2", String(name.prefix(3)).lowercased()] {
                guard let a = ReferenceScorer.score(name: name, query: q, config: .apps),
                      let f = ReferenceScorer.score(name: name, query: q, config: .files) else { continue }
                XCTAssertGreaterThanOrEqual(a, f, "\(name) / \(q)")
            }
        }
    }
}
