import AppKit
import XCTest
@testable import MonocleUI

/// Large Type's sizing and dismissal, without putting a window on screen.
@MainActor
final class LargeTypeTests: XCTestCase {
    private let screen = CGSize(width: 1440, height: 900)

    func testAShortWordIsSizedToFitEightyPercentOfTheWidth() {
        let size = LargeTypeLayout.fontSize(for: "Hello", screen: screen)
        let width = LargeTypeLayout.measure("Hello", size: size, width: .greatestFiniteMagnitude).width
        XCTAssertLessThanOrEqual(width, 1440 * 0.8)
        XCTAssertGreaterThan(size, 200, "huge type")
        XCTAssertLessThanOrEqual(size, 900 * LargeTypeLayout.maxSizeFraction, "a word alone is capped by the height")
    }

    func testLongerTextShrinksToAtMostFourLines() {
        let sentence = "The quick brown fox jumps over the lazy dog and keeps on running far away"
        let size = LargeTypeLayout.fontSize(for: sentence, screen: screen)
        let box = LargeTypeLayout.measure(sentence, size: size, width: 1440 * 0.8)
        let line = LargeTypeLayout.font(size: size).boundingRectForFont.height
        XCTAssertLessThanOrEqual(box.width, 1440 * 0.8)
        XCTAssertLessThanOrEqual(box.height, line * 4 + 1)
        XCTAssertLessThan(size, LargeTypeLayout.fontSize(for: "Hello", screen: screen))
        // Text cut at the character limit, which overflows the box even at the smallest size, gets
        // that size, and the cut is marked.
        let page = String(repeating: "word ", count: 2_000)
        XCTAssertEqual(LargeTypeLayout.fontSize(for: page, screen: CGSize(width: 400, height: 300)), LargeTypeLayout.minSize)
        XCTAssertTrue(LargeTypeLayout.attributed(page, size: 18).string.hasSuffix("\u{2026}"))
        XCTAssertFalse(LargeTypeLayout.attributed("Hello", size: 18).string.hasSuffix("\u{2026}"))
    }

    /// Longer prose is never drawn larger than shorter prose.
    func testTheSizeOnlyFallsAsProseGrows() {
        let words = "the quick brown fox jumps over the lazy dog and keeps on running "
        var previous = CGFloat.greatestFiniteMagnitude
        for length in stride(from: 50, through: 900, by: 50) {
            let text = String(String(repeating: words, count: 20).prefix(length))
            let size = LargeTypeLayout.fontSize(for: text, screen: screen)
            XCTAssertLessThanOrEqual(size, previous, "\(length) characters")
            previous = size
        }
    }

    /// A list with more lines than four gets a line each, still large, not the smallest size.
    func testSixShortLinesShrinkOnlyToFitTheBox() {
        let list = "Milk\nEggs\nBread\nButter\nApples\nTea"
        let size = LargeTypeLayout.fontSize(for: list, screen: screen)
        XCTAssertGreaterThan(size, 60, "still large type")
        let box = LargeTypeLayout.measure(list, size: size, width: 1440 * 0.8)
        XCTAssertLessThanOrEqual(box.height, 900 * 0.8)
        XCTAssertLessThanOrEqual(box.width, 1440 * 0.8)
    }

    func testTheFrameIsCentredOnTheScreen() {
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let frame = LargeTypeLayout.frame(for: "Hello", in: visible).frame
        XCTAssertEqual(frame.midX, visible.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, visible.midY, accuracy: 1)
        XCTAssertTrue(visible.contains(frame))
    }

    func testTheRoundedFont() {
        let font = LargeTypeLayout.font(size: 40)
        XCTAssertEqual(font.pointSize, 40)
        XCTAssertTrue(font.fontName.contains("Rounded"), "SF Pro Rounded: \(font.fontName)")
        XCTAssertTrue(font.fontName.contains("Semibold"), "Semibold: \(font.fontName)")
    }

    func testEscapeAKeyOrAClickDismisses() throws {
        // Made, never ordered front.
        let panel = LargeTypePanel(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
        var dismissed = 0
        panel.onDismiss = { dismissed += 1 }
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: 0, context: nil, characters: "\u{1B}",
                                                    charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
        panel.keyDown(with: escape)
        XCTAssertEqual(dismissed, 1)
        panel.cancelOperation(nil)
        XCTAssertEqual(dismissed, 2)
        let click = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        panel.mouseDown(with: click)
        XCTAssertEqual(dismissed, 3)
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.isVisible)
    }
}
