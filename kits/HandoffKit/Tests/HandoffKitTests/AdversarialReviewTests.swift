// Adversarial review of HandoffKit: tests written by the reviewer.
//
// Every test in this file FAILED against the sources as reviewed (28 Nov 2026).
// Each one pins a defect that has since been fixed; the test bodies are
// unchanged and now pass. Nothing here opens a URL, launches an app, touches a
// pasteboard or reads outside the kit folder.

import Foundation
import Testing
import HandoffKit

@Suite("Adversarial review: defects found")
struct AdversarialReviewTests {

    // MARK: Missing deliverables

    /// The brief requires a README.md stating the API, what is verified and
    /// what is not. The kit folder has none.
    @Test func readmeExists() {
        let kitRoot = URL(fileURLWithPath: #filePath)   // …/Tests/HandoffKitTests/<this file>
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let readme = kitRoot.appendingPathComponent("README.md")
        #expect(FileManager.default.fileExists(atPath: readme.path),
                "README.md is required by the brief and is missing from the kit folder")
    }

    // MARK: Truncation can turn a valid prompt into a blank one

    /// `build` refuses whitespace-only text with `.emptyText`, but checks
    /// before truncating. Text whose first 14,000 UTF-16 units are whitespace
    /// (pasted output with a long blank lead-in) passes the check and is then
    /// cut down to nothing but whitespace: Claude opens with a "prefilled"
    /// prompt of 14,000 spaces and the real question is dropped.
    @Test func truncationMustNotLeaveWhitespaceOnlyPrompt() throws {
        let text = String(repeating: " ", count: 14_000) + "what is this?"
        do {
            let result = try HandoffBuilder().build(.newChat(text: text), for: .claude)
            let query = URLComponents(url: try #require(result.plan.url), resolvingAgainstBaseURL: false)?
                .queryItems?.first?.value ?? ""
            let hasContent = query.unicodeScalars.contains { !$0.properties.isWhitespace }
            #expect(hasContent, "kept prompt is \(query.utf16.count) whitespace characters; the question was truncated away")
        } catch let error as HandoffError {
            // Refusing is also acceptable, as long as it is not a silent blank prompt.
            #expect(error == .emptyText || error == .textDoesNotFit)
        }
    }

    // MARK: A public limit value traps the process

    /// `HandoffLimits.maxURLLength` is a public `Int?` with no validation.
    /// `fit` computes `maxURLLength - fixedLength`, which overflows and traps
    /// for values near `Int.min`. Every other degenerate limit (0, -1,
    /// `maxTextLength: .min`) throws `.textDoesNotFit`; this one kills the host.
    @Test func extremeURLLimitMustThrowNotTrap() async {
        await #expect(processExitsWith: .success) {
            let builder = HandoffBuilder(limits: HandoffLimits(maxTextLength: nil, maxURLLength: .min))
            _ = try? builder.build(.newChat(text: "hi"), for: .claude)
        }
    }

    // MARK: Invisible-only text counts as a prompt

    /// "Text was empty or whitespace only" is refused, but text made only of
    /// invisible format characters (zero-width space, BOM, word joiner) is
    /// accepted and sent as a prompt the user cannot see. A stray BOM
    /// or zero-width space is what a copy from a web page or file leaves behind.
    @Test(arguments: ["\u{200B}", "\u{FEFF}", "\u{2060}", " \u{200B}\n"])
    func invisibleOnlyTextIsEmpty(text: String) {
        #expect(throws: HandoffError.emptyText) {
            try HandoffBuilder().build(.newChat(text: text), for: .claude)
        }
        #expect(throws: HandoffError.emptyText) {
            try HandoffBuilder().build(.newChat(text: text), for: .gemini)
        }
    }
}
