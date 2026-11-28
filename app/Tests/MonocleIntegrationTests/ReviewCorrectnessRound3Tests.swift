import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles
@testable import MonocleLearning
@testable import MonocleWebSearch

// REVIEW, round 3 (correctness and safety lens, against the integrated app with files, web
// searches, clipboard history and learning in). Each test states how the app should behave and
// FAILS as the code stands on 28 Nov 2026; the comment above it says what happens instead and
// why. Everything runs over the harness's fakes: a made-up home folder in the temporary
// directory, made-up applications, a recording host. Nothing of this Mac is read or acted on.
@MainActor
final class ReviewCorrectnessRound3Tests: XCTestCase {
    private func summary(_ rows: [Candidate]) -> String {
        rows.isEmpty ? "(no rows at all)" : rows.prefix(5).map { "\($0.item.title) <\($0.item.kind.rawValue)>" }.joined(separator: ", ")
    }

    private func pick(_ title: String, for text: String, in h: AppHarness, file: StaticString = #filePath, line: UInt = #line) {
        let rows = h.rows(text)
        guard let i = rows.firstIndex(where: { $0.item.title == title }) else {
            return XCTFail("no row \(title) for \"\(text)\": \(summary(rows))", file: file, line: line)
        }
        h.pipeline.recordPick(item: rows[i].item, position: i, actionID: .open, queryText: text, date: h.clock.now())
    }

    // MARK: 1. Exclusive word keywords swallow ordinary phrases

    /// `running `, `quit ` and `emoji ` are exclusive keywords (MonocleRunningApps, MonocleEmoji).
    /// The earlier sweep (`testNoTitleStartsWithAnExclusiveKeyword`) covers panes, commands and
    /// assistant rows only. With file search and the web-search fallback in, any phrase that
    /// begins with one of those words is a dead end: "running log" does not find the file
    /// "Running Log.xlsx", and "quit smoking" / "running shoes" show nothing at all, not even
    /// "Search Google for …" (the launcher ends in "No Results").
    func testAPhraseStartingWithAnExclusiveWordKeywordStillFindsFilesAndTheWebSearch() async {
        let h = await AppHarness(makeTree: { home in
            home.file("Documents/Running Log.xlsx")
            home.file("Documents/Quit Plan.txt")
            home.file("Documents/Emoji List.txt")
            return ["~/Documents"]
        })
        defer { h.remove() }
        // The keywords still do their job.
        XCTAssertEqual(h.rows("quit ").first?.item.kind.rawValue, "runningApp")
        XCTAssertEqual(h.rows("running sl").first?.item.title, "Slack")

        for (typed, file) in [("running log", "Running Log.xlsx"), ("quit plan", "Quit Plan.txt"), ("emoji list", "Emoji List.txt")] {
            let rows = h.rows(typed)
            XCTAssertTrue(rows.contains { $0.item.title == file && $0.item.kind == .file },
                          "\"\(typed)\" does not find the file \(file): \(summary(rows))")
        }
        for typed in ["quit smoking", "running shoes", "quit smoking tips", "emoji movie"] {
            let rows = h.rows(typed)
            XCTAssertTrue(rows.contains { $0.item.title == "Search Google for “\(typed)”" },
                          "\"\(typed)\" cannot be searched for: \(summary(rows))")
        }
    }

    // MARK: 2. A learned command reaches row 0 of a text it was never picked for

    /// A consequence of policy, not a slip of the code: SPEC 13 asks for weaker boosts on
    /// neighbouring texts, and MonocleLearningTests pins +9 on "c" for an application learned
    /// under "ch". The test asks for one narrower thing, so a fix scoped by kind satisfies both:
    /// a row that acts at once must not reach row 0 of a text it was never picked for. After
    /// Sleep was picked for "sl", the one-letter text "s" (where every name that starts with S
    /// ties at 40) gets +9 for Sleep, which puts it on row 0 above all fifty applications. Sleep
    /// runs at once, without a question, so "s" and Return (meant for Safari or Slack, as ever)
    /// now puts the Mac to sleep. The same happens with any command learned under two letters
    /// ("lo" for Lock Screen, "em" for Empty Trash, which at least asks).
    func testACommandLearnedUnderTwoLettersDoesNotTakeRowZeroOfTheOneLetterText() async throws {
        let h = await AppHarness()
        defer { h.remove() }
        XCTAssertEqual(h.top("s")?.kind, .app, "before anything is learned")
        pick("Sleep", for: "sl", in: h)
        pick("Sleep", for: "sl", in: h)
        XCTAssertEqual(h.top("sl")?.title, "Sleep", "the pick itself is honoured")

        let sleep = try XCTUnwrap(h.rows("sl").first?.item)
        let action = try XCTUnwrap(h.actions(for: sleep, query: "s").first)
        XCTAssertFalse(action.needsConfirmation, "Sleep runs at once: Return on it is not asked about")

        let rows = h.rows("s")
        XCTAssertEqual(rows.first?.item.kind, .app,
                       "\"s\" was never picked for Sleep, yet Return on it now sleeps the Mac: \(summary(rows))")
    }

    // MARK: 3. The Learning page names the wrong search

    /// A web search has one id whatever was typed ("keyword:wikipedia", "fallback:google"), and
    /// the Learning page asked the provider for the row's current title. The provider answers
    /// from the rows of the LAST text typed, so after learning Wikipedia for "w cats" and then
    /// typing "w dogs", the page listed the pick as "w cats → Search Wikipedia for “dogs”".
    /// (Integrator: the reviewer's version picked the Google fallback for "cats"; since the
    /// fallback searches are no longer learned at all (round 3, "typed search phrases are kept"),
    /// the same check is made with a keyword search, and the fallback's absence is asserted.)
    func testTheLearningPageNamesALearnedSearchByItsOwnText() async throws {
        let h = await AppHarness()
        defer { h.remove() }
        pick("Search Wikipedia for “cats”", for: "w cats", in: h)
        pick("Search Google for “cats”", for: "cats", in: h)
        h.rows("w dogs")                                         // anything typed afterwards
        let page = try XCTUnwrap(h.registrar.settingsPanes.first { $0.id == "Learning" })
        let labels = page.fields().map(\.label)
        let label = try XCTUnwrap(labels.first { $0.hasPrefix("w cats → ") }, "\(labels)")
        XCTAssertEqual(label, "w cats → Search Wikipedia for “cats”")
        XCTAssertFalse(labels.contains { $0.hasPrefix("cats → ") }, "a fallback search is not a learned pick: \(labels)")
        // The launcher's own rows for the latest text are untouched by the page asking.
        XCTAssertEqual(h.top("w dogs")?.title, "Search Wikipedia for “dogs”")
    }

    // MARK: 4. Browsing by path is case-sensitive

    /// "~/Documents/" lists the folder; "~/documents/" lists nothing and ends in "No Results",
    /// although the two are the same folder on this Mac's file system (and every name match in
    /// the launcher ignores case). `FileCatalog.entry(forPath:)` compares names exactly.
    func testBrowsingAFolderDoesNotDependOnTheCaseTheFolderIsTypedIn() async {
        let h = await AppHarness()
        defer { h.remove() }
        let asNamed = h.titles("~/Documents/")
        XCTAssertFalse(asNamed.isEmpty)
        XCTAssertEqual(h.titles("~/documents/"), asNamed)
        XCTAssertEqual(h.titles("~/DOCUMENTS/recipes/"), h.titles("~/Documents/Recipes/"))
    }
}
