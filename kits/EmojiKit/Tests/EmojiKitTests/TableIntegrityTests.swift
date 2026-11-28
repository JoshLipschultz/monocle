import Testing
@testable import EmojiKit

@Suite struct TableIntegrityTests {
    let index = EmojiIndex.bundled

    @Test func parsesWithoutIssues() {
        #expect(index.issues.isEmpty, "\(index.issues.prefix(5))")
        #expect(index.metadata["format"] == String(EmojiTable.formatVersion))
        let emoji = index.entries.filter { !$0.category.isTextSymbol }.count
        let symbols = index.entries.filter { $0.category.isTextSymbol }.count
        #expect(index.metadata["emoji"] == String(emoji))
        #expect(index.metadata["symbols"] == String(symbols))
        // The kit is specified for about 4k entries; the Mac's own list has about 1.9k base emoji.
        #expect(emoji > 1500)
        #expect(symbols > 100)
    }

    @Test func noEmptyNamesOrStrings() {
        for e in index.entries {
            #expect(!e.string.isEmpty)
            #expect(!e.name.isEmpty, "\(e.string)")
            #expect(e.name == e.name.trimmingCharacters(in: .whitespaces), "\(e.string)")
            #expect(!e.name.contains("\t") && !e.name.contains("\n"), "\(e.string)")
            #expect(!EmojiFold.words(of: e.name).isEmpty, "\(e.string) has no searchable word in its name")
        }
    }

    @Test func noDuplicateStrings() {
        #expect(Set(index.entries.map(\.string)).count == index.entries.count)
        // Emoji must also be distinct once tone and variation selectors are ignored.
        let emojiKeys = index.entries.filter { !$0.category.isTextSymbol }.map { EmojiText.lookupKey($0.string) }
        #expect(Set(emojiKeys).count == emojiKeys.count)
    }

    @Test func duplicateNamesAreOnlyTheSystemsOwn() {
        var byName: [String: [EmojiEntry]] = [:]
        for e in index.entries { byName[e.name, default: []].append(e) }
        let duplicated = byName.filter { $0.value.count > 1 }
        // No text symbol shares a name with anything (the builder adds "(text)").
        for (name, entries) in duplicated {
            #expect(entries.allSatisfy { !$0.category.isTextSymbol }, "\(name)")
        }
        // Apple's own names repeat for a handful of emoji ("fountain pen"); keep that small.
        #expect(duplicated.count <= 3, "\(duplicated.keys.sorted())")
    }

    @Test func everyEntryIsOneGraphemeCluster() {
        for e in index.entries {
            #expect(e.string.count == 1, "\(e.name)")
        }
    }

    @Test func skinToneVariantsAreSingleDistinctGraphemesThatRoundTrip() {
        let capable = index.entries.filter(\.supportsSkinTone)
        #expect(capable.count > 250)
        for e in capable {
            let variants = index.variants(of: e)
            #expect(variants.count == 6, "\(e.name)")
            #expect(Set(variants).count == 6, "\(e.name)")
            #expect(variants[0] == e.string)
            for (tone, v) in zip(EmojiSkinTone.allCases, variants) {
                #expect(v.count == 1, "\(e.name) \(tone)")
                #expect(EmojiText.skinTone(of: v) == tone, "\(e.name)")
                #expect(EmojiText.base(of: v) == e.string, "\(e.name) \(tone)")
                #expect(index.entry(for: v) == e, "\(e.name) \(tone)")
                #expect(!v.unicodeScalars.contains { $0.value == 0xFE0F } || tone == .none
                        || v.unicodeScalars.contains { $0.value == 0x200D }, "selector left beside a tone: \(e.name)")
            }
        }
        for e in index.entries where !e.supportsSkinTone {
            #expect(index.variants(of: e) == [e.string])
            #expect(EmojiText.skinTone(of: e.string) == .none)
        }
        // Text symbols and flags never take a tone.
        #expect(index.entries.filter { $0.category.isTextSymbol || $0.category == .flags }.allSatisfy { !$0.supportsSkinTone })
    }

    @Test func everyCategoryIsPopulatedAndGrouped() {
        #expect(index.categories == EmojiCategory.allCases)
        for c in EmojiCategory.allCases {
            #expect(!index.entries(in: c).isEmpty, "\(c)")
            #expect(!c.title.isEmpty)
        }
        // Table order is grouped by category, in display order.
        let order = index.entries.map(\.category.rawValue)
        #expect(order == order.sorted())
        #expect(index.entries(in: .flags).count > 250)
    }

    @Test func spotCheckCategories() {
        let expected: [(String, EmojiCategory)] = [
            ("😀", .smileysAndPeople), ("👍", .smileysAndPeople), ("🧑‍🚀", .smileysAndPeople), ("🫠", .smileysAndPeople),
            ("🐶", .animalsAndNature), ("🦊", .animalsAndNature), ("🐦‍🔥", .animalsAndNature),
            ("🍏", .foodAndDrink), ("🥑", .foodAndDrink), ("🍋‍🟩", .foodAndDrink),
            ("⚽️", .activity), ("🤸", .activity), ("🏄‍♀️", .activity),
            ("🚗", .travelAndPlaces), ("🛻", .travelAndPlaces),
            ("⌚️", .objects), ("🪛", .objects),
            ("❤️", .symbols), ("🧡", .symbols), ("❤️‍🔥", .symbols),
            ("🇫🇷", .flags), ("🏳️‍🌈", .flags), ("🏴‍☠️", .flags), ("🏁", .flags),
            ("→", .arrows), ("≠", .math), ("€", .currency), ("—", .punctuation), ("⌘", .keyboard),
        ]
        for (string, category) in expected {
            #expect(index.entry(for: string)?.category == category, "\(string)")
        }
    }

    @Test func keywordsAreFoldedWords() {
        for e in index.entries {
            for k in e.keywords {
                #expect(EmojiFold.words(of: k) == [k], "\(e.string): \(k)")
            }
            #expect(e.keywords.count <= 64)
        }
    }

    @Test func popularityRanksAreSane() {
        let ranked = index.entries.filter { $0.popularityRank > 0 }
        #expect(ranked.count > 300)
        #expect(index.entries.allSatisfy { $0.popularityRank >= 0 })
        // The two best-known favourites carry top ranks in the system data.
        #expect((index.entry(for: "😂")?.popularityRank ?? 99) <= 5)
        #expect((index.entry(for: "❤️")?.popularityRank ?? 99) <= 5)
    }

    @Test func exactStringsFindTheirOwnEntry() {
        for e in index.entries {
            #expect(index.entry(for: e.string) == e, "\(e.string) \(e.name)")
        }
        // The text symbol and the emoji with the same key stay apart.
        #expect(index.entry(for: "©")?.category == .punctuation)
        #expect(index.entry(for: "©️")?.category == .symbols)
        #expect(index.entry(for: "not an emoji") == nil)
        #expect(index.entry(for: "") == nil)
    }

    @Test func renderAndParseRoundTrip() {
        let parsed = EmojiTable.parse(EmojiTable.bundledText)
        let metadata = EmojiTable.bundledText.split(separator: "\n").prefix { $0.hasPrefix("#") }.map { line -> (String, String) in
            let parts = line.dropFirst().split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(parts[0]), String(parts[1]))
        }
        #expect(EmojiTable.render(entries: parsed.entries, metadata: metadata) == EmojiTable.bundledText)
    }
}

@Suite struct TableParserTests {
    @Test func skipsMalformedLinesAndReportsThem() {
        let text = [
            "#format=1",
            "#no equals sign",
            "😀\tp\t0\t5\tgrinning face\tgrin happy",
            "",
            "👍\tp\t1\t0\tthumbs up",
            "too\tfew",
            "ab\tp\t0\t0\ttwo characters",
            "😎\tz\t0\t0\tunknown category",
            "😎\tpp\t0\t0\tlong category",
            "😎\tp\t2\t0\tbad tone flag",
            "😎\tp\t0\t-1\tnegative rank",
            "😎\tp\t0\tx\tbad rank",
            "😎\tp\t0\t99999999\thuge rank",
            "😎\tp\t0\t0\t   ",
            "\tp\t0\t0\tempty string",
            "😀\tp\t0\t0\tduplicate",
            "😎\tp\t0\t0\ta\tb\tc\td",
            "—\tu\t0\t0\tem dash",
        ].joined(separator: "\n")
        let parsed = EmojiTable.parse(text)
        #expect(parsed.entries.map(\.string) == ["😀", "👍", "—"])
        #expect(parsed.metadata == ["format": "1"])
        #expect(parsed.issues.count == 12)
        #expect(parsed.issues.first?.line == 6)
        #expect(parsed.entries[0].keywords == ["grin", "happy"])
        #expect(parsed.entries[1].supportsSkinTone)
    }

    @Test func emptyAndGarbageTables() {
        #expect(EmojiTable.parse("").entries.isEmpty)
        #expect(EmojiTable.parse("\n\n\n").entries.isEmpty)
        #expect(EmojiTable.parse("\t\t\t\t\t\t\t").entries.isEmpty)
        #expect(EmojiTable.parse(String(repeating: "\u{0}\t", count: 500)).entries.isEmpty)
        let index = EmojiIndex(tableText: "garbage")
        #expect(index.entries.isEmpty)
        #expect(index.issues.count == 1)
        #expect(index.search("anything").isEmpty)
        #expect(index.search("").isEmpty)
        #expect(index.categories.isEmpty)
    }
}
