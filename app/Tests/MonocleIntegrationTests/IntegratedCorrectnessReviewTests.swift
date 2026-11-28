import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleCalc
@testable import MonocleRunningApps
@testable import MonocleSettingsPanes
@testable import MonocleSystemCommands

/// Independent correctness review of the integrated app (all modules registered together over
/// the fakes of `AppHarness`; nothing here reads the machine or has a side effect).
///
/// Every test in this file failed on the build the review looked at: each one pins a defect
/// described in the review. They were written to turn green when the defect is fixed, not to
/// be deleted, and they are green now (the fixes are listed in ARCHITECTURE section 14, "The
/// second review"). The tests themselves are as the reviewer wrote them.
@MainActor
final class IntegratedCorrectnessReviewTests: XCTestCase {
    private func summary(_ rows: [Candidate]) -> String {
        rows.prefix(4).map { "\($0.item.title) <\($0.item.kind.rawValue) \($0.score)>" }.joined(separator: ", ")
    }

    /// ARCHITECTURE section 14: a system command found through another name "never pushes down a
    /// row whose title shows what was typed". It does: the alias match scores one point under a
    /// NAME-START match, which is three points above what the engine gives an application for the
    /// same text at the start of a later word. So "light" (alias "light mode") puts Toggle Dark
    /// Mode, which acts at once, above Adobe Lightroom, and "power" (alias "power off") puts
    /// Shut Down above Microsoft PowerPoint.
    func testACommandFoundByAnotherNameDoesNotOutrankAnApplicationThatShowsTheTypedWord() async {
        let h = await AppHarness(appNames: ["Adobe Lightroom", "Microsoft PowerPoint", "Safari", "Notes"])
        defer { h.remove() }
        for (text, app) in [("li", "Adobe Lightroom"), ("lig", "Adobe Lightroom"), ("light", "Adobe Lightroom"),
                            ("pow", "Microsoft PowerPoint"), ("power", "Microsoft PowerPoint")] {
            let rows = h.rows(text)
            XCTAssertEqual(rows.first?.item.title, app, "\"\(text)\": \(summary(rows))")
            XCTAssertEqual(rows.first?.item.kind, .app, "\"\(text)\": \(summary(rows))")
        }
    }

    /// "Quit All Other Apps" and "Hide Others" are matched without a keyword by the subsequence
    /// engine, so they answer to scattered letters that are nobody's name. On the stock fixture
    /// "the" and "hot" put Hide Others on row 0, and "her" puts it above an application; Return
    /// there hides every other app without asking. (MonocleSystemCommands refuses subsequence
    /// matching for exactly this reason; `testKeywordScopedProvidersStaySilentWithoutTheirKeyword`
    /// says these two rows "answer to their names only".)
    func testTheRunningAppCommandsDoNotAnswerToScatteredLetters() async {
        let h = await AppHarness()
        defer { h.remove() }
        for text in ["the", "hot", "her", "ies", "tes"] {
            let rows = h.rows(text)
            for (index, row) in rows.enumerated() where row.item.kind == RunningAppsProvider.commandKind {
                XCTFail("\"\(text)\" is not the name of a command, yet row \(index) is \(row.item.title) (score \(row.score)); "
                    + "the list starts: \(summary(rows))")
            }
        }
        // Their names, and the starts of the words in them, still find them.
        XCTAssertEqual(h.top("hide")?.title, "Hide Others")
        XCTAssertEqual(h.top("quit")?.title, "Quit All Other Apps")
    }

    /// The exclusive keyword "switch " (running apps) swallows the System Settings page
    /// "Switch Control": "switch" alone lists it, and the moment its name is typed on ("switch c",
    /// "switch control") only the running-apps provider is asked and the list is empty.
    func testAPageWhoseNameStartsWithAKeywordIsStillFoundByItsName() async {
        let h = await AppHarness()
        defer { h.remove() }
        XCTAssertEqual(h.top("switch")?.title, "Switch Control", "found while the keyword is not complete")
        for text in ["switch c", "switch con", "switch control"] {
            let rows = h.rows(text)
            XCTAssertTrue(rows.contains { $0.item.kind == .settingsPane && $0.item.title == "Switch Control" },
                          "\"\(text)\": \(rows.isEmpty ? "no rows at all" : summary(rows))")
        }
    }

    /// CalcProvider: "half-typed or wrong, shows nothing" ("2+" is hidden). A number, "e" and a
    /// sign can only be the start of scientific notation, yet "1e+" and "1e-" show a pinned
    /// answer of 2.718281828 (1 times Euler's number, the trailing sign dropped) on the way to
    /// "1e-3*2". ("1e" and "2e" show the same kind of answer; those have a second reading, as
    /// "2pi" does, so they are left to the owner and not asserted here.)
    func testAHalfTypedExponentShowsNoAnswer() async {
        let h = await AppHarness()
        defer { h.remove() }
        for text in ["1e+", "1e-"] {
            let answer = h.rows(text).first { $0.item.kind == .calculation }
            XCTAssertNil(answer, "\"\(text)\" shows \(answer?.item.title ?? "")")
        }
        // The same trailing sign after an ordinary number is hidden, and the finished text is read as a number.
        XCTAssertNil(h.rows("2+").first { $0.item.kind == .calculation })
        XCTAssertEqual(h.top("1e3*2")?.title, "2,000")
    }
}
