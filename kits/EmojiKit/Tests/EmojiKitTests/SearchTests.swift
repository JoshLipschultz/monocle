import Testing
@testable import EmojiKit

@Suite struct SearchTests {
    let index = EmojiIndex.bundled

    @Test func namedLookups() {
        #expect(index.first("thumbs up") == "👍")
        #expect(index.first("heart") == "❤️")
        #expect(index.first("flag france") == "🇫🇷")
        #expect(index.first("france") == "🇫🇷")
        #expect(index.first("command key") == "⌘")
        #expect(index.first("command") == "⌘")
        #expect(index.first("option key") == "⌥")
        #expect(index.first("control key") == "⌃")
        #expect(index.first("shift key") == "⇧")
        #expect(index.first("em dash") == "—")
        #expect(index.first("en dash") == "–")
        #expect(index.top("euro", 2).contains("€"))
        #expect(index.first("euro sign") == "€")
        #expect(index.first("not equal") == "≠")
        #expect(index.first("ellipsis") == "…")
        #expect(index.first("thumbs down") == "👎")
        #expect(index.first("fire") == "🔥")
        #expect(index.first("rocket") == "🚀")
        #expect(index.first("pizza") == "🍕")
        #expect(index.top("japan", 2).contains("🇯🇵"))
        #expect(index.first("flag japan") == "🇯🇵")
        #expect(index.first("flag of japan") == "🇯🇵")
    }

    @Test func keywordAndAliasLookups() {
        #expect(index.top("cmd", 3).contains("⌘"))
        #expect(index.top("alt", 5).contains("⌥"))
        #expect(index.top("backspace", 3).contains("⌫"))
        // A keyword hit ranks below hits in a name, so these are found but not first.
        #expect(index.top("fr", 50).contains("🇫🇷"))
        #expect(index.top("french", 10).contains("🇫🇷"))
        #expect(index.top("happy", 50).contains("😀"))
        #expect(index.top("love", 10).contains("❤️"))
        #expect(index.top("gbp", 3).contains("£"))
        #expect(index.top("times", 10).contains("×"))
        #expect(index.top("right arrow", 5).contains("→"))
        #expect(index.top("right arrow", 5).contains("➡️"))
    }

    @Test func caseAccentsAndShortcodePunctuationAreIgnored() {
        #expect(index.first("THUMBS UP") == "👍")
        #expect(index.first(":thumbs_up:") == "👍")
        #expect(index.first("  thumbs   up  ") == "👍")
        #expect(index.first("thumbs-up") == "👍")
        #expect(index.first("Flag: France") == "🇫🇷")
        // "flag of Côte d’Ivoire" is found with or without the accent and apostrophe.
        #expect(index.first("cote divoire") == "🇨🇮")
        #expect(index.first("côte d’ivoire") == "🇨🇮")
        #expect(index.first("CÔTE D'IVOIRE") == "🇨🇮")
    }

    @Test func prefixesWordStartsAndSubstrings() {
        #expect(index.top("thum", 3).contains("👍"))
        #expect(index.top("fran", 3).contains("🇫🇷"))
        // Word start inside a name: "up" starts the second word of "thumbs up".
        #expect(index.top("up thumbs", 3).contains("👍"))
        // Substring of a name word, three letters or more.
        #expect(index.top("umbs", 5).contains("👍"))
        #expect(index.top("burger", 5).contains("🍔"))
        // Two letters never match inside a word: "um" must not find "thumbs up" by substring.
        let um = index.search("um", limit: 500).map { index.entries[$0.index] }
        for e in um {
            let words = EmojiFold.words(of: e.name) + e.keywords
            #expect(words.contains { $0.hasPrefix("um") }, "\(e.name)")
        }
    }

    @Test func everyQueryWordMustMatch() {
        #expect(index.search("thumbs zzzz").isEmpty)
        #expect(index.search("zzzzqq").isEmpty)
        let both = index.search("flag red", limit: 100).map { index.entries[$0.index] }
        #expect(!both.isEmpty)
        for e in both {
            let words = EmojiFold.words(of: e.name) + e.keywords
            #expect(words.contains { $0.contains("flag") } && words.contains { $0.contains("red") }, "\(e.name)")
        }
    }

    @Test func resultsAreSortedAndLimited() {
        for query in ["a", "s", "he", "face", "flag", "arrow", "red heart", ""] {
            for limit in [1, 3, 10, 50, 5000] {
                let r = index.search(query, limit: limit)
                #expect(r.count <= limit)
                #expect(r.count <= index.entries.count)
                #expect(r.map(\.score) == r.map(\.score).sorted(by: >), "\(query)")
                #expect(Set(r.map(\.index)).count == r.count)
            }
        }
        // A smaller limit is a prefix of a larger one.
        let ten = index.search("face", limit: 10), fifty = index.search("face", limit: 50)
        #expect(Array(fifty.prefix(10)) == ten)
        #expect(index.search("face", limit: 5000).count > 50)
    }

    @Test func emptyQueryReturnsThePopularOnes() {
        let top = index.top("", 5)
        #expect(top.count == 5)
        #expect(top.contains("😂"))
        #expect(top.contains("❤️"))
        #expect(index.top("   ", 5) == top)
        #expect(index.top(":", 5) == top)
        #expect(index.top("?!,.-_", 5) == top)
    }

    @Test func anEmojiAsTheQueryFindsItself() {
        #expect(index.top("👍") == ["👍"])
        #expect(index.top("👍🏽") == ["👍"])
        #expect(index.top(" 🇫🇷 ") == ["🇫🇷"])
        #expect(index.top("⌘") == ["⌘"])
        #expect(index.top("—") == ["—"])
        #expect(index.top("\u{263A}") == ["☺️"]) // unqualified form finds the qualified entry
    }

    @Test func malformedQueriesNeverTrap() {
        let long = String(repeating: "thumbs up ", count: 2_000)
        let queries: [String] = [
            "", " ", "\t\n", "\u{0}", "\u{0}\u{0}heart", "\u{7F}", "\u{1B}[0m", "'", "''''", "o'", "'''a",
            "\u{200D}", "\u{FE0F}", "🏽", "🏽🏽", "\u{200D}👍\u{200D}", "\u{1F1EB}", "\u{1F1EB}\u{1F1EB}\u{1F1EB}",
            "\u{E0067}\u{E007F}", "\u{FFFD}", "\u{FFFF}", "e\u{301}\u{301}\u{301}\u{301}", "\u{202E}heart", "\u{FEFF}",
            "日本", "сердце", "قلب", "ß", "ﬁre", "ＨＥＡＲＴ", "İ", "ǆ",
            long, String(repeating: "a", count: 10_000), String(repeating: "é", count: 5_000),
            String(repeating: "a b ", count: 5_000), String(repeating: "👍", count: 3_000),
            String(repeating: "x", count: 96), String(repeating: "x", count: 97), String(repeating: "h ", count: 9),
            "a b c d e f g h i j k l m n o p",
        ]
        for q in queries {
            for limit in [-5, 0, 1, 10, Int.max] {
                let r = index.search(q, limit: limit)
                #expect(r.count <= max(0, min(limit, index.entries.count)))
                #expect(r.allSatisfy { index.entries.indices.contains($0.index) })
            }
        }
        #expect(index.search("heart", limit: 0).isEmpty)
        #expect(index.search("heart", limit: -1).isEmpty)
        // Width folding: full-width letters search like ASCII.
        #expect(index.first("ＨＥＡＲＴ") == "❤️")
        // Only the first 8 words count; the rest are ignored rather than failing the match.
        #expect(index.first("thumbs up thumbs up thumbs up thumbs up zzzz") == "👍")
    }

    @Test func reusedBufferGivesTheSameResults() {
        var buffer: [EmojiIndex.Match] = []
        for q in ["heart", "", "zzzz", "flag france", "👍"] {
            index.search(q, limit: 20, usageBonus: nil, into: &buffer)
            #expect(buffer == index.search(q, limit: 20))
        }
        index.search("heart", limit: 20, into: &buffer)
        #expect(buffer == index.search("heart", limit: 20))
        index.search("heart", limit: 0, into: &buffer)
        #expect(buffer.isEmpty)
        // A usage array of the wrong length is ignored, not read out of bounds.
        index.search("heart", limit: 20, usageBonus: [1, 2, 3], into: &buffer)
        #expect(buffer == index.search("heart", limit: 20))
    }
}

/// Scoring rules, on a small hand-made table so they do not depend on system data.
@Suite struct ScoringTests {
    let index = EmojiIndex(entries: [
        EmojiEntry(string: "A", name: "red heart", category: .symbols, popularityRank: 0, keywords: ["love"]),
        EmojiEntry(string: "B", name: "heart with arrow", category: .symbols, keywords: ["cupid"]),
        EmojiEntry(string: "C", name: "hearts", category: .symbols),
        EmojiEntry(string: "D", name: "sweetheart", category: .symbols),
        EmojiEntry(string: "E", name: "cupid", category: .symbols, keywords: ["heart"]),
        EmojiEntry(string: "F", name: "bow", category: .symbols, keywords: ["heartfelt"]),
        EmojiEntry(string: "G", name: "pill", category: .symbols, keywords: ["sweetheart"]),
        EmojiEntry(string: "H", name: "heart", category: .symbols),
        EmojiEntry(string: "H", name: "duplicate string is dropped", category: .symbols),
        EmojiEntry(string: "", name: "empty string is dropped", category: .symbols),
    ])

    @Test func tiersOrderResults() {
        // whole name > first name word > later name word > name prefix > keyword > keyword prefix
        // > name substring > keyword substring
        #expect(index.top("heart") == ["H", "B", "A", "C", "E", "F", "D", "G"])
        #expect(index.entries.count == 8)
    }

    @Test func wholeNameBeatsLongerNames() {
        #expect(index.first("red heart") == "A")
        #expect(index.first("heart with") == "B")
        #expect(index.top("cupid", 2) == ["E", "B"])
    }

    @Test func popularityBreaksTiesOnly() {
        let i = EmojiIndex(entries: [
            EmojiEntry(string: "X", name: "blue ball", category: .objects),
            EmojiEntry(string: "Y", name: "red ball", category: .objects, popularityRank: 1),
            EmojiEntry(string: "Z", name: "ball", category: .objects, popularityRank: 400),
        ])
        #expect(i.top("ball") == ["Z", "Y", "X"])
        #expect(i.top("") == ["Y", "Z", "X"])
    }

    @Test func shortWordsMatchOnlyAtWordStarts() {
        #expect(index.top("ea").isEmpty)        // inside "heart" only
        #expect(index.top("he").count == 6)     // starts a word in six entries
        #expect(index.top("art").count == 8)    // three letters: substring allowed
    }
}
