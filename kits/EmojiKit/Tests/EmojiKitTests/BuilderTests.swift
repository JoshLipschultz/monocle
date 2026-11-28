import Foundation
import Testing
@testable import EmojiKit
@testable import EmojiTableBuilder

/// Writes files in the layout of the system resources, for fake source directories.
enum FakeResources {
    struct Record {
        var string: String
        var name = ""
        var rank = 0
        var baseIndex = 0
        var toneGender: UInt16 = 0
    }

    /// Bytes in the `emojimeta.dat` layout documented on `EmojiMetaParser`.
    static func meta(_ records: [Record]) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] { le16(v & 0xFFFF) + le16((v >> 16) & 0xFFFF) }
        let stringsStart = 10 + records.count * 16
        var strings: [UInt8] = []
        var emojiOffsets: [Int] = [], nameOffsets: [Int?] = []
        for r in records {
            emojiOffsets.append(stringsStart + strings.count)
            strings += Array(r.string.utf8) + [0]
        }
        for r in records {
            if r.name.isEmpty { nameOffsets.append(nil); continue }
            nameOffsets.append(stringsStart + strings.count)
            strings += Array(r.name.utf8) + [0]
        }
        let size = stringsStart + strings.count
        var out: [UInt8] = le16(0) + le16(records.count) + le16(0) + le32(size)
        for (i, r) in records.enumerated() {
            out += le16(0) + le16(Int(r.toneGender)) + le16(r.baseIndex) + le16(r.rank)
            out += le32(emojiOffsets[i]) + le32(nameOffsets[i] ?? size)
        }
        return Data(out + strings)
    }

    static func plist(_ object: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
    }

    /// A small but complete fake of the three resources.
    static func write(to dir: URL, meta: Data?, names: [String: String]?, keywords: [String: [String: [String: Any]]]?) throws {
        let fm = FileManager.default
        if let meta { try meta.write(to: dir.appendingPathComponent(EmojiSourcePath.meta)) }
        if let names {
            try fm.createDirectory(at: dir.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
            try plist(names).write(to: dir.appendingPathComponent(EmojiSourcePath.appleNames))
        }
        if let keywords {
            try fm.createDirectory(at: dir.appendingPathComponent("SearchModel-en"), withIntermediateDirectories: true)
            try plist(keywords).write(to: dir.appendingPathComponent(EmojiSourcePath.keywords))
        }
    }

    /// Anchors of all eight picker groups in order, a duplicate, tone variants and a later addition.
    static let records: [Record] = [
        Record(string: "😀", name: "GRINNING FACE", rank: 3),            // 1
        Record(string: "👍", name: "THUMBS UP SIGN", rank: 1),           // 2
        Record(string: "☝️", name: "WHITE UP POINTING INDEX"),           // 3
        Record(string: "🐶", name: "DOG FACE"),                          // 4
        Record(string: "🍏", name: "GREEN APPLE"),                       // 5
        Record(string: "⚽️", name: "SOCCER BALL"),                       // 6
        Record(string: "🚗", name: "AUTOMOBILE"),                        // 7
        Record(string: "🏁", name: "CHEQUERED FLAG"),                    // 8 (in travel by order, a flag by rule)
        Record(string: "⌚️", name: "WATCH"),                             // 9
        Record(string: "❤️", name: "HEAVY BLACK HEART", rank: 2),        // 10
        Record(string: "🇦🇩"),                                           // 11
        Record(string: "🇫🇷"),                                           // 12
        Record(string: "👍🏻", baseIndex: 2, toneGender: 0x10),           // 13
        Record(string: "👍🏼", baseIndex: 2, toneGender: 0x30),
        Record(string: "👍🏽", baseIndex: 2, toneGender: 0x40),
        Record(string: "👍🏾", baseIndex: 2, toneGender: 0x50),
        Record(string: "👍🏿", baseIndex: 2, toneGender: 0x60),
        Record(string: "\u{261D}\u{1F3FB}", baseIndex: 3), Record(string: "\u{261D}\u{1F3FC}", baseIndex: 3),
        Record(string: "\u{261D}\u{1F3FD}", baseIndex: 3), Record(string: "\u{261D}\u{1F3FE}", baseIndex: 3),
        Record(string: "\u{261D}\u{1F3FF}", baseIndex: 3),
        Record(string: "\u{2764}", name: "HEAVY BLACK HEART", rank: 9),  // 23: unqualified duplicate of 10
        Record(string: "🦊", name: "FOX FACE"),                          // 24: after the picker block
        Record(string: "🧑‍🚀"),                                          // 25: sequence, no name anywhere
        Record(string: "👋", name: "WAVING HAND SIGN"),                  // 26: base without variants listed
        Record(string: "👨‍🤝‍👨"),                                        // 27: visual duplicate, dropped
        Record(string: "🍋‍🟩"),                                          // 28: follows its first scalar... which is not listed
    ]
}

@Suite struct MetaParserTests {
    @Test func parsesAWellFormedFile() throws {
        let records = try EmojiMetaParser.parse(FakeResources.meta(FakeResources.records))
        #expect(records.count == FakeResources.records.count)
        #expect(records[0] == EmojiMetaRecord(index: 1, flags: 0, toneGender: 0, baseIndex: 0, rank: 3, string: "😀", unicodeName: "GRINNING FACE"))
        #expect(records[12].baseIndex == 2)
        #expect(records[12].toneGender == 0x10)
        #expect(records[10].unicodeName == "")
        #expect(try EmojiMetaParser.parse(FakeResources.meta([])).isEmpty)
    }

    @Test func rejectsMalformedFiles() throws {
        let good = FakeResources.meta(FakeResources.records)
        #expect(throws: EmojiMetaError.tooShort) { try EmojiMetaParser.parse(Data()) }
        #expect(throws: EmojiMetaError.tooShort) { try EmojiMetaParser.parse(Data([0, 0, 1])) }
        // Truncated: the declared size no longer matches.
        #expect(throws: EmojiMetaError.self) { try EmojiMetaParser.parse(good.prefix(good.count - 1)) }
        #expect(throws: EmojiMetaError.self) { try EmojiMetaParser.parse(good.prefix(40)) }
        #expect(throws: EmojiMetaError.self) { try EmojiMetaParser.parse(good + Data([0])) }

        func patched(_ offset: Int, _ bytes: [UInt8]) -> Data {
            var d = [UInt8](good)
            d.replaceSubrange(offset..<offset + bytes.count, with: bytes)
            return Data(d)
        }
        // Record count far larger than the file.
        #expect(throws: EmojiMetaError.recordsOverrun) { try EmojiMetaParser.parse(patched(2, [0xFF, 0xFF])) }
        // Emoji offset of record 1 pointing past the end, into the header, and into the records.
        #expect(throws: EmojiMetaError.badStringOffset(record: 1)) { try EmojiMetaParser.parse(patched(18, [0xFF, 0xFF, 0xFF, 0x7F])) }
        #expect(throws: EmojiMetaError.badStringOffset(record: 1)) { try EmojiMetaParser.parse(patched(18, [0, 0, 0, 0])) }
        #expect(throws: EmojiMetaError.badStringOffset(record: 1)) { try EmojiMetaParser.parse(patched(18, [12, 0, 0, 0])) }
        // Name offset out of range.
        #expect(throws: EmojiMetaError.badStringOffset(record: 1)) { try EmojiMetaParser.parse(patched(22, [0xFE, 0xFF, 0xFF, 0xFF])) }
        // Base index beyond the record count.
        #expect(throws: EmojiMetaError.badBaseIndex(record: 1)) { try EmojiMetaParser.parse(patched(14, [0xFF, 0xFF])) }
        // Invalid UTF-8 in the first string.
        let stringsStart = 10 + FakeResources.records.count * 16
        #expect(throws: EmojiMetaError.badUTF8(record: 1)) { try EmojiMetaParser.parse(patched(stringsStart, [0xFF])) }
        // Last string not NUL-terminated.
        #expect(throws: EmojiMetaError.self) { try EmojiMetaParser.parse(patched(good.count - 1, [0x41])) }
    }

    @Test func randomBytesNeverTrap() {
        var generator = SystemRandomNumberGenerator()
        let good = [UInt8](FakeResources.meta(FakeResources.records))
        for round in 0..<300 {
            var bytes: [UInt8]
            if round % 2 == 0 {
                bytes = (0..<Int.random(in: 0...400, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
                if bytes.count >= 10 { // make the size check pass so the deeper checks are reached
                    let n = bytes.count
                    bytes[6] = UInt8(n & 0xFF); bytes[7] = UInt8(n >> 8); bytes[8] = 0; bytes[9] = 0
                }
            } else {
                bytes = good
                for _ in 0..<3 { bytes[Int.random(in: 10..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator) }
            }
            _ = try? EmojiMetaParser.parse(Data(bytes))
        }
    }
}

@Suite struct BuilderTests {
    static let names = [
        "😀": "grinning face", "👍": "thumbs up", "☝️": "index pointing up", "🐶": "dog face", "🍏": "green apple",
        "⚽️": "football", "🚗": "car", "🏁": "chequered flag", "⌚️": "watch", "❤️": "red heart",
        "🇦🇩": "flag of Andorra", "🇫🇷": "flag of France", "🦊": "fox",
    ]
    static var keywords: [String: [String: [String: Any]]] {
        [
            "2": ["like": ["w": 5], "“Yes”": ["w": 9], "thumbs": ["w": 1], "of": ["w": 3], "a-ok": ["w": 2]],
            "12": ["french": ["w": 2], "france": ["w": 9]],
            "23": ["love": ["w": 1]],            // keyed by the unqualified duplicate
            "999": ["nothing": ["w": 1]],        // no such record
            "x": ["bad": ["w": 1]],              // not a number
        ]
    }

    func build(meta: Data?, names: [String: String]?, keywords: [String: [String: [String: Any]]]?) throws -> EmojiTableBuilder.Output {
        try withTemporaryDirectory { dir in
            try FakeResources.write(to: dir, meta: meta, names: names, keywords: keywords)
            return EmojiTableBuilder.build(source: DirectoryEmojiSource(root: dir), osDescription: "test OS")
        }
    }

    func entry(_ output: EmojiTableBuilder.Output, _ string: String) -> EmojiEntry? {
        output.entries.first { $0.string == string }
    }

    func checkIntegrity(_ output: EmojiTableBuilder.Output) {
        let parsed = EmojiTable.parse(output.tableText)
        #expect(parsed.issues.isEmpty, "\(parsed.issues.prefix(3))")
        #expect(parsed.entries == output.entries)
        #expect(Set(output.entries.map(\.string)).count == output.entries.count)
        #expect(output.entries.allSatisfy { !$0.name.isEmpty && $0.string.count == 1 })
        #expect(parsed.metadata["os"] == "test OS")
        #expect(output.report.emojiCount + output.report.symbolCount == output.entries.count)
        // The embedded Swift literal holds the text unchanged.
        let source = EmojiTableBuilder.swiftSource(tableText: output.tableText)
        let open = source.range(of: "#\"\"\"\n")!, close = source.range(of: "\n\"\"\"#", options: .backwards)!
        #expect(String(source[open.upperBound..<close.lowerBound]) == output.tableText)
    }

    @Test func buildsFromAllThreeResources() throws {
        let out = try build(meta: FakeResources.meta(FakeResources.records), names: Self.names, keywords: Self.keywords)
        checkIntegrity(out)
        #expect(out.report.used == [EmojiSourcePath.meta, EmojiSourcePath.appleNames, EmojiSourcePath.keywords])
        #expect(out.report.unavailable.isEmpty)

        let thumbs = try #require(entry(out, "👍"))
        #expect(thumbs.name == "thumbs up")
        #expect(thumbs.supportsSkinTone)
        #expect(thumbs.popularityRank == 1)
        #expect(thumbs.category == .smileysAndPeople)
        // Heaviest first; punctuation stripped; the name's own words and stop words left out.
        #expect(thumbs.keywords == ["yes", "like", "ok"])

        // The unqualified duplicate merged into the qualified entry, bringing its keywords.
        #expect(entry(out, "\u{2764}") == nil)
        let heart = try #require(entry(out, "❤️"))
        #expect(heart.popularityRank == 2)
        #expect(heart.keywords == ["love"])
        #expect(heart.category == .symbols)

        // Tone support needs all five system variants.
        #expect(entry(out, "☝️")?.supportsSkinTone == true)
        #expect(entry(out, "👋")?.supportsSkinTone == false)
        #expect(entry(out, "😀")?.supportsSkinTone == false)

        // Categories: picker order inside the block, rules outside it, flags by rule everywhere.
        #expect(entry(out, "🐶")?.category == .animalsAndNature)
        #expect(entry(out, "🍏")?.category == .foodAndDrink)
        #expect(entry(out, "⚽️")?.category == .activity)
        #expect(entry(out, "🚗")?.category == .travelAndPlaces)
        #expect(entry(out, "⌚️")?.category == .objects)
        #expect(entry(out, "🏁")?.category == .flags)
        #expect(entry(out, "🇫🇷")?.category == .flags)
        #expect(entry(out, "🦊")?.category == .animalsAndNature)
        #expect(entry(out, "🧑‍🚀")?.category == .smileysAndPeople)
        #expect(entry(out, "🍋‍🟩")?.category == .foodAndDrink)

        // Flags get their region code as a keyword.
        #expect(entry(out, "🇫🇷")?.keywords == ["fr", "french"])
        // Names fall back per entry: emojimeta's name, then Unicode scalar names.
        #expect(entry(out, "👋")?.name == "waving hand sign")
        #expect(entry(out, "🧑‍🚀")?.name == "adult, rocket")
        #expect(out.report.nameSources == ["AppleName": 13, "emojimeta": 1, "unicode": 2])

        // Skin-tone variants are not entries; the visual duplicate is dropped and reported.
        #expect(entry(out, "👍🏽") == nil)
        #expect(entry(out, "👨‍🤝‍👨") == nil)
        #expect(out.report.dropped.count == 1)
        #expect(out.report.emojiCount == 16)

        // The curated symbols are always there.
        #expect(entry(out, "⌘")?.name == "command key")
        #expect(entry(out, "—")?.category == .punctuation)
        #expect(out.report.symbolCount > 150)

        // The result is searchable end to end.
        let index = EmojiIndex(tableText: out.tableText)
        #expect(index.first("thumbs up") == "👍")
        #expect(index.first("france") == "🇫🇷")
        #expect(index.first("command key") == "⌘")
    }

    @Test func eachResourceIsOptional() throws {
        let meta = FakeResources.meta(FakeResources.records)

        // No names: emojimeta's Unicode-style names, then scalar names.
        var out = try build(meta: meta, names: nil, keywords: Self.keywords)
        checkIntegrity(out)
        #expect(entry(out, "👍")?.name == "thumbs up sign")
        #expect(entry(out, "🇫🇷")?.name == "flag of France")
        #expect(entry(out, "👍")?.keywords.contains("like") == true)
        #expect(out.report.unavailable.count == 1)

        // No keywords: names only.
        out = try build(meta: meta, names: Self.names, keywords: nil)
        checkIntegrity(out)
        #expect(entry(out, "👍")?.keywords == [])
        #expect(entry(out, "🇫🇷")?.keywords == ["fr"])
        #expect(EmojiIndex(tableText: out.tableText).first("thumbs up") == "👍")

        // No emojimeta: Unicode enumeration, Apple's names where they exist, keywords unusable.
        out = try build(meta: nil, names: Self.names, keywords: Self.keywords)
        checkIntegrity(out)
        #expect(entry(out, "👍")?.name == "thumbs up")
        #expect(entry(out, "👎")?.name == "thumbs down sign")
        #expect(out.report.used == [EmojiSourcePath.appleNames])
        #expect(out.report.unavailable.count == 2)
    }

    @Test func fallsBackToUnicodeAlone() throws {
        let out = EmojiTableBuilder.build(source: EmptyEmojiSource(), osDescription: "test OS")
        checkIntegrity(out)
        #expect(out.report.used.isEmpty)
        #expect(out.report.unavailable.count == 3)
        #expect(EmojiTable.parse(out.tableText).metadata["sources"] == "unicode")
        #expect(out.report.emojiCount > 1300)

        #expect(entry(out, "😀")?.name == "grinning face")
        #expect(entry(out, "😀")?.category == .smileysAndPeople)
        #expect(entry(out, "👍")?.supportsSkinTone == true)
        #expect(entry(out, "❤️")?.name == "heavy black heart")
        #expect(entry(out, "❤️")?.string.unicodeScalars.count == 2) // variation selector added
        #expect(entry(out, "🇫🇷")?.name == "flag of France")
        #expect(entry(out, "🇫🇷")?.keywords == ["fr"])
        #expect(entry(out, "1️⃣")?.name == "keycap digit one")
        #expect(entry(out, "🐶")?.category == .animalsAndNature)
        #expect(entry(out, "🍕")?.category == .foodAndDrink)
        #expect(entry(out, "🚀")?.category == .travelAndPlaces)
        // Components are not entries.
        #expect(entry(out, "🏽") == nil)
        #expect(entry(out, "\u{1F1EB}") == nil)
        #expect(entry(out, "🦰") == nil)
        #expect(entry(out, "1") == nil)

        let index = EmojiIndex(tableText: out.tableText)
        #expect(index.issues.isEmpty)
        #expect(index.first("thumbs up") == "👍")
        #expect(index.first("flag france") == "🇫🇷")
        #expect(index.first("command key") == "⌘")
        for e in index.entries where e.supportsSkinTone {
            for v in index.variants(of: e) { #expect(v.count == 1, "\(e.name)") }
        }
    }

    @Test func unusableResourcesAreReportedNotFatal() throws {
        let garbage = Data("this is not a plist or an emoji file at all".utf8)
        let out = try withTemporaryDirectory { dir -> EmojiTableBuilder.Output in
            let fm = FileManager.default
            try garbage.write(to: dir.appendingPathComponent(EmojiSourcePath.meta))
            try fm.createDirectory(at: dir.appendingPathComponent("en.lproj"), withIntermediateDirectories: true)
            try FakeResources.plist(["an", "array"]).write(to: dir.appendingPathComponent(EmojiSourcePath.appleNames))
            try fm.createDirectory(at: dir.appendingPathComponent("SearchModel-en"), withIntermediateDirectories: true)
            try garbage.write(to: dir.appendingPathComponent(EmojiSourcePath.keywords))
            return EmojiTableBuilder.build(source: DirectoryEmojiSource(root: dir), osDescription: "test OS")
        }
        checkIntegrity(out)
        #expect(out.report.used.isEmpty)
        #expect(out.report.unavailable.count == 3)
        #expect(entry(out, "😀")?.name == "grinning face")
    }

    @Test func oddValuesInsideTheResourcesAreSkipped() throws {
        var records = FakeResources.records
        records.append(.init(string: "ab", name: "TWO CHARACTERS"))     // not one grapheme
        records.append(.init(string: "🏽", name: "LONE MODIFIER"))      // a component
        records.append(.init(string: "\u{FE0F}", name: "LONE SELECTOR"))
        records.append(.init(string: "🦰", name: "RED HAIR"))
        records.append(.init(string: "🤖", name: "TAB\tAND\nNEWLINE"))
        let keywords: [String: [String: [String: Any]]] = [
            "2": ["tab\tword": ["w": 1], "": ["w": 2], "x": ["w": 3], "ok": ["w": "heavy"], "fine": ["no weight": 1]],
        ]
        let out = try build(meta: FakeResources.meta(records), names: ["👍": "", "😀": "  grinning\tface \n"], keywords: keywords)
        checkIntegrity(out)
        #expect(entry(out, "ab") == nil)
        #expect(entry(out, "🏽") == nil)
        #expect(entry(out, "🦰") == nil)
        #expect(entry(out, "🤖")?.name == "tab and newline")
        #expect(entry(out, "😀")?.name == "grinning face")
        #expect(entry(out, "👍")?.name == "thumbs up sign") // empty Apple name falls through
        #expect(Set(entry(out, "👍")?.keywords ?? []) == ["tab", "word", "ok", "fine"])
    }

    @Test func withoutAnchorsEveryCategoryComesFromRules() throws {
        let records = FakeResources.records.filter { $0.string != "🍏" } // an anchor missing
            .map { r -> FakeResources.Record in var r = r; r.baseIndex = 0; return r }
            .filter { !$0.string.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } }
        let out = try build(meta: FakeResources.meta(records), names: Self.names, keywords: nil)
        checkIntegrity(out)
        #expect(out.report.unavailable.contains { $0.hasPrefix("picker order") })
        #expect(entry(out, "🐶")?.category == .animalsAndNature)
        #expect(entry(out, "😀")?.category == .smileysAndPeople)
        #expect(entry(out, "🚗")?.category == .travelAndPlaces)
        #expect(entry(out, "🇫🇷")?.category == .flags)
        #expect(out.report.categorySources["pickerOrder"] == nil)
    }

    @Test func symbolCatalogIsWellFormed() {
        let items = SymbolCatalog.items
        #expect(items.count > 150)
        #expect(Set(items.map(\.string)).count == items.count)
        #expect(Set(items.map(\.name)).count == items.count)
        for item in items {
            #expect(item.string.count == 1, "\(item.name)")
            #expect(item.category.isTextSymbol, "\(item.name)")
            #expect(!EmojiFold.words(of: item.name).isEmpty, "\(item.string)")
            #expect(!item.string.unicodeScalars.contains { $0.properties.isEmojiPresentation }, "\(item.name) would draw as emoji")
        }
        // Every catalog line parsed: no line was skipped as malformed.
        let lines = SymbolCatalog.groups.reduce(0) { $0 + $1.1.split(separator: "\n").count }
        #expect(lines == items.count)
    }
}

/// Checks the checked-in table against this Mac. Reads the system's CoreEmoji
/// resources (read-only); writes nothing.
@Suite struct BundledTableFreshnessTests {
    @Test func bundledTableMatchesWhatTheGeneratorProducesOnThisMac() throws {
        let bundled = EmojiTable.parse(EmojiTable.bundledText)
        let os = EmojiTableBuilder.currentOSDescription
        let out = EmojiTableBuilder.build(source: DirectoryEmojiSource.system, osDescription: os)
        // Whatever the system offers today, the generator must produce a sound table.
        let fresh = EmojiTable.parse(out.tableText)
        #expect(fresh.issues.isEmpty)
        #expect(fresh.entries.count > 1400)
        print("[EmojiKit] generator on this Mac:\n\(out.report.summary)")

        guard bundled.metadata["os"] == os else {
            print("[EmojiKit] bundled table was generated on '\(bundled.metadata["os"] ?? "?")', this Mac is '\(os)': not compared. Run `swift run emojikit-generate` to refresh.")
            return
        }
        guard bundled.metadata["sources"] == fresh.metadata["sources"] else {
            print("[EmojiKit] system resources differ from those the bundled table used: not compared.")
            return
        }
        #expect(out.tableText == EmojiTable.bundledText, "the checked-in table is stale: run `swift run emojikit-generate --output Sources/EmojiKit/Generated/BundledEmojiTable.swift`")
    }

    @Test func systemToneVariantsMatchSynthesizedOnes() throws {
        guard let data = DirectoryEmojiSource.system.data(at: EmojiSourcePath.meta),
              let records = try? EmojiMetaParser.parse(data) else {
            print("[EmojiKit] emojimeta.dat not readable on this Mac: skipped.")
            return
        }
        // Every tone form the kit can produce for a bundled entry is a string the system lists
        // as a variant of that same emoji.
        let systemStrings = Set(records.map(\.string))
        let index = EmojiIndex.bundled
        var checked = 0
        for e in index.entries where e.supportsSkinTone {
            for v in index.variants(of: e).dropFirst() {
                #expect(systemStrings.contains(v), "\(e.name): \(v)")
                checked += 1
            }
        }
        #expect(checked > 1200)
    }
}
