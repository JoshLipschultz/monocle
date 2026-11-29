// TextKit tests: every transform on fixtures, Unicode included, and the cases that must say nil.

import Foundation
import Testing
@testable import TextKit

private let us = Locale(identifier: "en_US")
private let tr = Locale(identifier: "tr_TR")

private func apply(_ t: TextTransform, _ text: String, _ locale: Locale = us) -> String? { t.apply(to: text, locale: locale) }

@Suite struct CaseTransforms {
    @Test func uppercaseLowercaseTitle() {
        #expect(apply(.uppercase, "hello world") == "HELLO WORLD")
        #expect(apply(.lowercase, "Hello World") == "hello world")
        #expect(apply(.titleCase, "hello big world") == "Hello Big World")
    }

    @Test func turkishDottedIUnderTurkishLocale() {
        #expect(apply(.uppercase, "istanbul", tr) == "İSTANBUL")
        #expect(apply(.uppercase, "istanbul", us) == "ISTANBUL")
        #expect(apply(.lowercase, "ISPARTA", tr) == "ısparta")
        #expect(apply(.titleCase, "izmir", tr) == "İzmir")
    }

    @Test func emojiAndCombiningMarksSurvive() {
        #expect(apply(.uppercase, "cafe\u{301} 👋🏽") == "CAFE\u{301} 👋🏽")
        #expect(apply(.uppercase, "straße") == "STRASSE")
    }

    @Test func nothingToChangeIsNil() {
        #expect(apply(.uppercase, "HELLO") == nil)
        #expect(apply(.lowercase, "hello") == nil)
        #expect(apply(.titleCase, "Hello World") == nil)
        #expect(apply(.uppercase, "1234") == nil)
    }
}

@Suite struct ProgrammerCases {
    @Test func camelSnakeKebab() {
        #expect(apply(.camelCase, "hello big world") == "helloBigWorld")
        #expect(apply(.snakeCase, "Hello Big World") == "hello_big_world")
        #expect(apply(.kebabCase, "Hello big_world") == "hello-big-world")
    }

    @Test func onlyForTwoToEightWordsOnOneLine() {
        #expect(apply(.camelCase, "hello") == nil)
        #expect(apply(.camelCase, "one two three four five six seven eight nine") == nil)
        #expect(apply(.snakeCase, "hello\nworld") == nil)
        #expect(apply(.camelCase, "{\"a\": 1}") == nil, "JSON is not a phrase")
        #expect(apply(.kebabCase, "Hello, world.") == nil)
        #expect(apply(.kebabCase, "one two three four five six seven eight") == "one-two-three-four-five-six-seven-eight")
    }
}

@Suite struct LineTransforms {
    @Test func trimOnlyWhenItChangesSomething() {
        #expect(apply(.trimWhitespace, "  hi \n") == "hi")
        #expect(apply(.trimWhitespace, "hi there") == nil)
    }

    @Test func sortIsLocaleAwareNumericAndStable() {
        #expect(apply(.sortLines, "item 10\nitem 2\nItem 1") == "Item 1\nitem 2\nitem 10")
        // Finder's order, as localizedStandardCompare gives it.
        let mixed = ["b", "A", "a", "B", "é", "e10", "e9"]
        let finder = mixed.sorted { $0.compare($1, options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering],
                                               range: nil, locale: us) == .orderedAscending }
        #expect(apply(.sortLines, mixed.joined(separator: "\n")) == finder.joined(separator: "\n"))
        #expect(finder.firstIndex(of: "e9")! < finder.firstIndex(of: "e10")!, "numbers by value")
        // Identical lines keep their order (a stable sort), and duplicates stay.
        #expect(apply(.sortLines, "b\na\nb") == "a\nb\nb")
        #expect(apply(.sortLines, "c\nb\na\n") == "a\nb\nc\n", "a trailing line break stays")
        #expect(apply(.sortLines, "only one line") == nil)
        #expect(apply(.sortLines, "a\nb") == nil, "already sorted")
    }

    @Test func removeDuplicatesKeepsFirstOccurrencesInOrder() {
        #expect(apply(.removeDuplicateLines, "b\na\nb\nc\na") == "b\na\nc")
        #expect(apply(.removeDuplicateLines, "a\nb") == nil)
        #expect(apply(.removeDuplicateLines, "one line") == nil)
    }
}

@Suite struct Encodings {
    @Test func urlEncodeAndDecode() {
        #expect(apply(.urlEncode, "a b&c=d/é") == "a%20b%26c%3Dd%2F%C3%A9")
        #expect(apply(.urlDecode, "a%20b%26c") == "a b&c")
        #expect(apply(.urlDecode, "100%") == nil, "not valid percent-encoding")
        #expect(apply(.urlDecode, "plain") == nil)
        #expect(apply(.urlEncode, "plain") == nil, "nothing to encode")
    }

    @Test func base64() {
        #expect(apply(.base64Encode, "hello") == "aGVsbG8=")
        #expect(apply(.base64Decode, "aGVsbG8=") == "hello")
        #expect(apply(.base64Decode, "aGVsbG8") == "hello", "missing padding is tolerated")
        #expect(apply(.base64Decode, "8J+Riw==") == "👋")
        #expect(apply(.base64Decode, "hello") == nil, "not valid Base64")
        #expect(apply(.base64Decode, "test") == nil, "decodes to bytes that are not UTF-8 text")
    }

    @Test func json() {
        #expect(apply(.prettyJSON, "{\"b\":1,\"a\":[1,2,{}],\"s\":\"x, y: {z}\"}")
                == "{\n  \"b\": 1,\n  \"a\": [\n    1,\n    2,\n    {}\n  ],\n  \"s\": \"x, y: {z}\"\n}")
        #expect(apply(.minifyJSON, "{\n  \"a\" : \"x y\",\n  \"b\" : 1.0\n}") == "{\"a\":\"x y\",\"b\":1.0}")
        #expect(apply(.minifyJSON, "{\"a\":1}") == nil, "already minified")
        #expect(apply(.prettyJSON, "abc") == nil)
        #expect(apply(.minifyJSON, "{not json}") == nil)
        #expect(apply(.prettyJSON, "{\"a\":\"\\\"}\"}") == "{\n  \"a\": \"\\\"}\"\n}", "escaped quotes stay inside the string")
    }
}

@Suite struct Summaries {
    @Test func countSummary() {
        #expect(apply(.count, "Hello big world.\nSecond line") == "5 words \u{00B7} 28 characters \u{00B7} 2 lines")
        #expect(apply(.count, "one") == "1 word \u{00B7} 3 characters \u{00B7} 1 line")
        #expect(TextTransform.countSummary(String(repeating: "a ", count: 1200), locale: us).hasPrefix("1,200 words"))
    }

    @Test func sha256() {
        #expect(apply(.sha256, "hello") == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
    }

    @Test func titlesCarryTheSearchWords() {
        #expect(TextTransform.base64Encode.title.lowercased().contains("64"))
        #expect(TextTransform.prettyJSON.title.contains("JSON"))
        #expect(Set(TextTransform.allCases.map(\.title)).count == TextTransform.allCases.count)
    }
}

/// A row whose result is worked out only when drawn must not show and then say "No change", so
/// for those transforms `mayApply` answers exactly what `apply` would.
@Suite struct LazyRowsAreExact {
    static let fixtures = ["Monocle", "hello", "hello world", "hello_world", "hello-world", "helloWorld", "a b&c", "a\nb\nc",
                           "c\nb\na", "b\nB\na", "item 2\nitem 10", "item 10\nitem 2", "{\"a\":1}", "  x ", "100%", "\u{1F44B}"]

    @Test func mayApplyIsExactForLazyTransforms() {
        for t in TextTransform.allCases where !t.needsResultToDecide {
            for text in LazyRowsAreExact.fixtures {
                #expect(t.mayApply(to: text, locale: us) == (apply(t, text) != nil), "\(t) on \(text)")
            }
        }
    }

    @Test func wordsAlreadyInTheirCaseOfferNothing() {
        #expect(!TextTransform.urlEncode.mayApply(to: "Monocle"), "nothing to encode in a plain word")
        #expect(TextTransform.urlEncode.mayApply(to: "a b"))
        #expect(apply(.snakeCase, "hello_world") == nil)
        #expect(apply(.kebabCase, "hello-world") == nil)
        #expect(apply(.camelCase, "hello world") == "helloWorld")
        #expect(TextTransform.snakeCase.needsResultToDecide, "decided by its result, so a no-op row never shows")
    }

    @Test func sortLinesIsDecidedByAnInOrderCheck() {
        #expect(!TextTransform.sortLines.needsResultToDecide)
        #expect(!TextTransform.sortLines.mayApply(to: "a\nB\nc", locale: us), "in order, case-insensitively")
        #expect(!TextTransform.sortLines.mayApply(to: "item 2\nitem 10", locale: us), "in order, numbers by value")
        #expect(TextTransform.sortLines.mayApply(to: "b\na", locale: us))
        let sorted = (0..<2_500).map { String(format: "%04d", $0) }.joined(separator: "\n")
        #expect(!TextTransform.sortLines.mayApply(to: sorted, locale: us))
    }
}

@Suite struct Snippets {
    @Test func oneLine() {
        #expect(TextSnippets.oneLine("a\n\n  b\tc  ") == "a b c")
        #expect(TextSnippets.oneLine("abcdef", limit: 3) == "abc\u{2026}")
    }

    @Test func suggestedFileName() {
        #expect(TextSnippets.suggestedFileName(for: "Meeting notes: for Thursday, the 4th and more") == "Meeting notes for Thursday the.txt")
        #expect(TextSnippets.suggestedFileName(for: "a/b") == "a b.txt")
        #expect(TextSnippets.suggestedFileName(for: "  !!! ") == "Text.txt")
    }
}
