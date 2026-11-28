import XCTest
import MonocleCore
@testable import MonocleApps

// REVIEW (correctness lens): ranking of common short queries over the stock apps in
// /System/Applications (Apple's own names, the same on every Mac) plus a few
// well-known third-party names given here as fixtures. No user folder is read and no
// name from /Applications or ~/Applications is printed.
final class ReviewCorrectnessStockRankingTests: XCTestCase {
    static let thirdPartyFixtures = ["Google Chrome", "Visual Studio Code", "Adobe Photoshop 2026", "Slack", "WhatsApp",
                                     "Telegram", "Xcode", "Microsoft Teams", "Microsoft PowerPoint", "Postman", "VLC",
                                     "Sublime Text", "TextMate", "iTerm", "Spotify", "Steam", "Signal", "Sketch", "Zoom",
                                     "Safari", "Finder"]  // Apple's, but not under /System/Applications

    func names() -> [String] {
        let stock = AppScanner.scan(folders: ["/System/Applications", "/System/Applications/Utilities"], allowList: [])
        return Array(Set(stock.map(\.name) + Self.thirdPartyFixtures)).sorted()
    }

    func top(_ query: String, _ names: [String], _ n: Int = 8) -> [(String, Int32)] {
        var engine = MatchEngine(config: .apps, names: names)
        var hits: [Hit] = []
        _ = engine.query(query, into: &hits)
        return hits.prefix(n).map { (names[$0.id], $0.score) }
    }

    func testPrintTopRowsForCommonShortQueries() throws {
        let all = names()
        try XCTSkipIf(all.count < 40, "stock applications are not visible to this process")
        for q in ["ch", "te", "ps", "vs", "sys", "sa", "s", "c", "m", "t", "no", "ca", "pr", "fi", "set", "act", "term", "ph",
                  "gc", "vsc", "pp", "ss", "am", "st", "ma", "me", "mu", "co", "sp", "sc"] {
            let rows = top(q, all).map { "\($0.0) \($0.1)" }.joined(separator: " | ")
            print("REVIEW rank \(q): \(rows)")
        }
    }

    /// Orders a Mac user would call wrong. Each is asserted the way it should be.
    func testCommonQueriesPutTheObviousAppFirst() throws {
        let all = names()
        try XCTSkipIf(all.count < 40, "stock applications are not visible to this process")
        func first(_ q: String) -> String { top(q, all, 1).first?.0 ?? "" }
        func index(_ q: String, _ name: String) -> Int { top(q, all, 50).firstIndex { $0.0 == name } ?? 999 }
        XCTAssertEqual(first("sa"), "Safari")
        XCTAssertEqual(first("term"), "Terminal")
        if all.contains("System Settings") { XCTAssertEqual(first("sys"), "System Settings") }
        XCTAssertEqual(first("vs"), "Visual Studio Code")
        XCTAssertEqual(first("gc"), "Google Chrome")
        XCTAssertLessThan(index("ps", "Adobe Photoshop 2026"), 50, "ps still finds Photoshop")
        XCTAssertLessThan(index("sa", "Slack"), index("sa", "WhatsApp"))
        // Prefix of a single-word name against initials of a multi-word name.
        XCTAssertLessThan(index("te", "Terminal"), index("te", "Microsoft Teams"))
        XCTAssertLessThan(index("ch", "Chess"), 2)
        XCTAssertLessThan(index("ch", "Google Chrome"), 3)
    }
    /// The real scan on this Mac finds the stock apps a user reaches for first. Only Apple's own
    /// names are checked and nothing else is printed.
    func testTheRealScanFindsTheStockAppsPeopleLaunch() throws {
        let records = AppScanner.scan(folders: AppScanner.standardFolders, allowList: AppScanner.defaultAllowList)
        try XCTSkipIf(records.count < 20, "applications are not visible to this process")
        let names = Set(records.map(\.name))
        for expected in ["Finder", "Terminal", "System Settings", "Mail", "Activity Monitor"] {
            XCTAssertTrue(names.contains(expected), "\(expected) is missing from the scan")
        }
        // /Applications/Safari.app is a symlink into the Safari cryptex and carries the Finder "hidden" flag
        // (ls -lO: "restricted,hidden"); its target is not hidden. isHiddenHelper() drops it.
        try XCTSkipIf(!FileManager.default.fileExists(atPath: "/Applications/Safari.app"), "no Safari here")
        XCTExpectFailure("REVIEW: Safari is not indexed: the hidden-flag rule rejects the /Applications/Safari.app symlink") {
            XCTAssertTrue(names.contains("Safari"), "Safari is missing from the scan")
        }
        XCTAssertTrue(AppScanner.isHiddenHelper("/Applications/Safari.app") ==
                      !names.contains("Safari"), "the hidden-flag rule is what decides it")
        let duplicates = Dictionary(grouping: records, by: \.name).filter { $0.value.count > 1 }.count
        print("REVIEW scan: \(records.count) applications, \(duplicates) display names occur more than once")
    }
}
