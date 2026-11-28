import Foundation
import Testing
@testable import SelectionKit

@Suite struct SelectedItemTests {
    @Test func titles() {
        #expect(SelectedItem.files([URL(fileURLWithPath: "/Users/x/Report.pdf")]).displayTitle() == "Report.pdf")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/Applications/Safari.app", isDirectory: true)]).displayTitle() == "Safari")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/Users/x/Projects", isDirectory: true)]).displayTitle() == "Projects")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/", isDirectory: true)]).displayTitle() == "/")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/.app")]).displayTitle() == ".app")
        let three = (1...3).map { URL(fileURLWithPath: "/f\($0)") }
        #expect(SelectedItem.files(three).displayTitle() == "3 items")
        #expect(SelectedItem.none.displayTitle() == "")
        #expect(SelectedItem.files([]).displayTitle() == "")
    }

    @Test func longFileNamesAreCutInTheMiddleKeepingTheExtension() {
        func title(_ name: String, _ max: Int) -> String {
            SelectedItem.files([URL(fileURLWithPath: "/tmp/" + name)]).displayTitle(maximumLength: max)
        }
        let long = String(repeating: "a", count: 100) + "zz.pdf"
        let t = title(long, 20)
        #expect(t.count == 20)
        #expect(t.hasSuffix("zz.pdf") && t.hasPrefix("aaa") && t.contains("…"))
        #expect(title("short.pdf", 20) == "short.pdf")
        #expect(title(String(repeating: "b", count: 30), 10) == "bbbbb…bbbb")
        // An extension too long for the budget is cut like the rest of the name.
        #expect(title("x." + String(repeating: "e", count: 30), 8).count == 8)
        #expect(title(long, 1) == "…")
        #expect(title(long, 0) == "…")
        #expect(title(long, 2).count == 2)
        #expect(title(".hidden-file-with-a-long-name", 8).count == 8)
    }

    @Test func textTitleIsTheFirstWords() {
        #expect(SelectedItem.text("Hello   world\n\nagain").displayTitle() == "Hello world again")
        let long = SelectedItem.text("The quick brown fox jumps over the lazy dog and keeps on running far away")
        let title = long.displayTitle(maximumLength: 30)
        #expect(title == "The quick brown fox jumps over…")
        #expect(title.count <= 31)
        let oneWord = SelectedItem.text(String(repeating: "x", count: 100)).displayTitle(maximumLength: 10)
        #expect(oneWord == String(repeating: "x", count: 10) + "…")
        #expect(SelectedItem.text("  short  ").displayTitle() == "short")
        #expect(SelectedItem.text("abc").displayTitle(maximumLength: 0) == "a…")
    }

    @Test func symbols() {
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a.pdf")]).symbolName == "doc.richtext")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a.PNG")]).symbolName == "photo")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a.zip")]).symbolName == "doc.zipper")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a.swift")]).symbolName == "doc")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/d", isDirectory: true)]).symbolName == "folder")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/X.app", isDirectory: true)]).symbolName == "app")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]).symbolName == "doc.on.doc")
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a", isDirectory: true), URL(fileURLWithPath: "/b", isDirectory: true)]).symbolName == "folder")
        #expect(SelectedItem.text("x").symbolName == "text.quote")
        #expect(SelectedItem.none.symbolName == "questionmark.square.dashed")
    }

    @Test func normalisation() {
        #expect(SelectedItem.files([]).normalized == .none)
        #expect(SelectedItem.text("").normalized == .none)
        #expect(SelectedItem.text("\u{00A0}\u{2003}\n").normalized == .none)
        #expect(SelectedItem.text(" a ").normalized == .text(" a "), "text is kept as selected")
        #expect(SelectedItem.files([URL(string: "https://x.org")!]).normalized == .none)
        #expect(SelectedItem.files([URL(fileURLWithPath: "/a/../b"), URL(fileURLWithPath: "/b")]).normalized == .files([URL(fileURLWithPath: "/a/../b")]))
        #expect(SelectedItem.none.isNone)
    }

    @Test func sourceAppBundleIDComparison() {
        let app = SourceApp(bundleID: "com.Apple.Finder", name: "Finder")
        #expect(app.hasBundleID("com.apple.finder"))
        #expect(!app.hasBundleID(nil))
        #expect(!SourceApp(bundleID: nil, name: "x").hasBundleID("x"))
    }
}

@Suite struct ErrorMappingTests {
    @Test(arguments: [
        (0, SelectionReadResult?.none),
        (-1743, .permissionNeeded(.denied)),
        (-1744, .permissionNeeded(.notDetermined)),
        (-1712, .failed(.timedOut)),
        (-600, .failed(.appNotRunning)),
        (-609, .failed(.appNotRunning)),
        (-1728, .nothingSelected),
        (-1700, .failed(.unexpectedReply)),
        (-128, .failed(.userCancelled)),
        (-1708, .failed(.appleEvent(-1708))),
    ])
    func appleEventStatus(code: Int, expected: SelectionReadResult?) {
        #expect(AppleEventStatusMapping.readResult(forOSStatus: code) == expected)
    }

    @Test func automationPermissionStatus() {
        #expect(AppleEventStatusMapping.permissionStatus(forOSStatus: 0) == .granted)
        #expect(AppleEventStatusMapping.permissionStatus(forOSStatus: -1743) == .denied)
        #expect(AppleEventStatusMapping.permissionStatus(forOSStatus: -1744) == .notDetermined)
        #expect(AppleEventStatusMapping.permissionStatus(forOSStatus: -600) == .unknown)
    }

    @Test(arguments: [
        (0, SelectionReadResult?.none),
        (-25211, .permissionNeeded(.notGranted)),
        (-25212, .nothingSelected),
        (-25205, .nothingSelected),
        (-25208, .nothingSelected),
        (-25202, .nothingSelected),
        (-25204, .failed(.timedOut)),
        (-25200, .failed(.accessibility(-25200))),
    ])
    func accessibilityError(code: Int, expected: SelectionReadResult?) {
        #expect(AccessibilityErrorMapping.readResult(forAXError: code) == expected)
    }

    @Test(arguments: [
        (0, false), (-25205, false), (-25212, false),
        (-25204, true), (-25202, true), (-25211, true), (-25200, true), (-1, true),
    ])
    func subroleReadErrorsFailClosed(code: Int, secure: Bool) {
        #expect(AccessibilityErrorMapping.subroleErrorMeansSecure(forAXError: code) == secure)
    }
}
