import Foundation
import EmojiKit

/// Builds the bundled table from this Mac's emoji resources, falling back to
/// Unicode properties for whatever is missing. Pure function of its source:
/// it reads through `EmojiSourceReading` and writes nothing.
public enum EmojiTableBuilder {
    /// What the build found and used, for the generator's output and the README.
    public struct Report: Sendable {
        /// Resources that were read and used.
        public var used: [String] = []
        /// Resources that were missing or unusable, with the reason.
        public var unavailable: [String] = []
        public var emojiCount = 0
        public var symbolCount = 0
        public var toneCapableCount = 0
        public var rankedCount = 0
        public var withKeywordsCount = 0
        /// Where the names came from: "AppleName", "emojimeta", "unicode".
        public var nameSources: [String: Int] = [:]
        /// How categories were assigned: "pickerOrder", "rule".
        public var categorySources: [String: Int] = [:]
        /// Base emoji that have system skin-tone variants this kit does not offer
        /// (their variants are not the base with a modifier inserted).
        public var toneVariantsNotSynthesized: [String] = []
        /// Entries dropped, with the reason.
        public var dropped: [String] = []

        public var summary: String {
            var lines = ["used: " + (used.isEmpty ? "Unicode properties only" : used.joined(separator: ", "))]
            if !unavailable.isEmpty { lines.append("unavailable: " + unavailable.joined(separator: "; ")) }
            lines.append("emoji: \(emojiCount), symbols: \(symbolCount), tone-capable: \(toneCapableCount), ranked: \(rankedCount), with keywords: \(withKeywordsCount)")
            lines.append("names from: \(nameSources.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
            lines.append("categories from: \(categorySources.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
            if !toneVariantsNotSynthesized.isEmpty {
                lines.append("system tone variants not offered for: " + toneVariantsNotSynthesized.joined(separator: " "))
            }
            if !dropped.isEmpty { lines.append("dropped: " + dropped.joined(separator: "; ")) }
            return lines.joined(separator: "\n")
        }
    }

    public struct Output: Sendable {
        public let entries: [EmojiEntry]
        /// The table text (see `EmojiTable`).
        public let tableText: String
        public let report: Report
    }

    static let stopWords: Set<String> = ["a", "an", "and", "the", "of", "with", "in", "on", "for", "to", "or"]
    static let maxKeywords = 64

    /// Long forms the system keeps only as the base of mixed-skin-tone pairs.
    /// They draw exactly like "👬", "👭", "👫" and "🤝", which are listed.
    static let visualDuplicates: Set<String> = ["👨‍🤝‍👨", "👩‍🤝‍👩", "👩‍🤝‍👨", "🫱‍🫲"]

    /// The system lists skin-tone forms of "👪", but its picker has never
    /// offered them and whether the font draws them is unverified: left out.
    static let toneExcluded: Set<String> = ["👪"]

    /// - Parameters:
    ///   - source: where to read the system resources from.
    ///   - osDescription: recorded in the table header, so a later run can
    ///     tell whether a different table means a different macOS.
    public static func build(source: any EmojiSourceReading, osDescription: String) -> Output {
        var report = Report()

        // 1. Read what is there. Each resource is optional on its own.
        var records: [EmojiMetaRecord]? = nil
        if let data = source.data(at: EmojiSourcePath.meta) {
            do {
                records = try EmojiMetaParser.parse(data)
                report.used.append(EmojiSourcePath.meta)
            } catch {
                report.unavailable.append("\(EmojiSourcePath.meta) (\(error))")
            }
        } else {
            report.unavailable.append("\(EmojiSourcePath.meta) (not found)")
        }

        var appleNames: [String: String] = [:] // by lookup key
        if let data = source.data(at: EmojiSourcePath.appleNames),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for (emoji, value) in plist {
                if let name = value as? String { appleNames[EmojiText.lookupKey(emoji)] = name }
            }
            report.used.append(EmojiSourcePath.appleNames)
        } else {
            report.unavailable.append("\(EmojiSourcePath.appleNames) (not found or not a string table)")
        }

        var terms: [Int: [(String, Double)]] = [:] // record index -> terms, heaviest first
        if records != nil {
            if let data = source.data(at: EmojiSourcePath.keywords),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
                for (key, value) in plist {
                    guard let index = Int(key), let dict = value as? [String: Any] else { continue }
                    var list: [(String, Double)] = []
                    for (term, info) in dict {
                        let weight = ((info as? [String: Any])?["w"] as? NSNumber)?.doubleValue ?? 0
                        list.append((term, weight))
                    }
                    list.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
                    terms[index] = list
                }
                report.used.append(EmojiSourcePath.keywords)
            } else {
                report.unavailable.append("\(EmojiSourcePath.keywords) (not found or not a dictionary)")
            }
        } else {
            report.unavailable.append("\(EmojiSourcePath.keywords) (needs \(EmojiSourcePath.meta) to map its keys)")
        }

        // 2. The base emoji, in source order.
        struct Draft {
            var string: String
            var name = ""
            var rank = 0
            var tone = false
            var keywords: [String] = []
            var docs: [Int] = []
            var inPickerBlock = false
            var category: EmojiCategory? = nil
        }
        var drafts: [Draft] = []
        var draftByKey: [String: Int] = [:]
        var pickerBlockEnd = 0

        if let records {
            // The picker-ordered block: valid if the anchors appear in order.
            var anchorIndex: [Int] = []
            for (anchor, _) in CategoryRules.anchors {
                if let r = records.first(where: { $0.baseIndex == 0 && EmojiText.lookupKey($0.string) == anchor }) {
                    anchorIndex.append(r.index)
                }
            }
            let anchorsValid = anchorIndex.count == CategoryRules.anchors.count && zip(anchorIndex, anchorIndex.dropFirst()).allSatisfy { $0 < $1 }
            if anchorsValid {
                var end = anchorIndex.last!
                while end < records.count, UnicodeEmoji.regionCode(ofFlag: records[end].string) != nil { end += 1 }
                pickerBlockEnd = end // 1-based index of the last flag in the block
            } else {
                report.unavailable.append("picker order (category anchors not found in order; all categories by rule)")
            }
            func pickerCategory(_ index: Int) -> EmojiCategory? {
                guard anchorsValid, index <= pickerBlockEnd else { return nil }
                var result: EmojiCategory? = nil
                for (i, start) in anchorIndex.enumerated() where index >= start { result = CategoryRules.anchors[i].1 }
                return result
            }

            var systemBaseOfString: [String: Int] = [:]
            for r in records where systemBaseOfString[r.string] == nil { systemBaseOfString[r.string] = r.baseIndex }
            var variantBases = Set<Int>()
            for r in records where r.baseIndex != 0 { variantBases.insert(r.baseIndex) }

            // Every record that carries no skin-tone modifier is an entry of
            // its own. That is every record without a base link, plus the
            // hair styles ("👩‍🦰" and the like), which the system links to
            // "👩" / "👨" / "🧑" as variants although they are separate emoji
            // with their own names, search terms and skin-tone forms.
            for r in records {
                let key = EmojiText.lookupKey(r.string)
                let scalars = Array(r.string.unicodeScalars)
                if scalars.contains(where: { (0x1F3FB...0x1F3FF).contains($0.value) }) { continue } // a skin-tone variant
                if key.isEmpty || r.string.count != 1 {
                    report.dropped.append("record \(r.index) (not one grapheme cluster)"); continue
                }
                if scalars.count == 1, (0x1F9B0...0x1F9B3).contains(scalars[0].value) { continue }  // hair components
                if visualDuplicates.contains(key) {
                    report.dropped.append("\(r.string) (draws the same as a single-scalar emoji already listed)"); continue
                }
                if let existing = draftByKey[key] {
                    // An unqualified duplicate ("☺" after "☺️"): merge what it adds.
                    if drafts[existing].rank == 0 { drafts[existing].rank = r.rank }
                    drafts[existing].docs.append(r.index)
                    continue
                }
                var d = Draft(string: r.string)
                d.rank = r.rank
                d.docs = [r.index]
                d.inPickerBlock = r.index <= pickerBlockEnd
                d.category = CategoryRules.structural(r.string) ?? pickerCategory(r.index)
                if let name = appleNames[key], !name.isEmpty {
                    d.name = name; report.nameSources["AppleName", default: 0] += 1
                } else if !r.unicodeName.isEmpty {
                    d.name = r.unicodeName.lowercased(); report.nameSources["emojimeta", default: 0] += 1
                } else {
                    d.name = UnicodeEmoji.name(of: r.string); report.nameSources["unicode", default: 0] += 1
                }
                // Skin tones: offered only if all five synthesized forms are emoji the system lists.
                let synthesized = EmojiSkinTone.allCases.dropFirst().map { EmojiText.applying($0, to: r.string) }
                d.tone = !toneExcluded.contains(key)
                    && synthesized.allSatisfy { $0 != r.string && systemBaseOfString[$0] == r.index }
                if !d.tone, variantBases.contains(r.index) { report.toneVariantsNotSynthesized.append(r.string) }
                draftByKey[key] = drafts.count
                drafts.append(d)
            }
        } else {
            for item in UnicodeEmoji.enumerate() {
                let key = EmojiText.lookupKey(item.string)
                guard draftByKey[key] == nil, item.string.count == 1 else { continue }
                var d = Draft(string: item.string)
                if let name = appleNames[key], !name.isEmpty {
                    d.name = name; report.nameSources["AppleName", default: 0] += 1
                } else {
                    d.name = item.name; report.nameSources["unicode", default: 0] += 1
                }
                d.keywords = item.keywords
                let scalars = Array(item.string.unicodeScalars)
                d.tone = scalars[0].properties.isEmojiModifierBase
                draftByKey[key] = drafts.count
                drafts.append(d)
            }
        }

        // 3. Categories for everything outside the picker block.
        let pickerCategoryByKey: [String: EmojiCategory] = Dictionary(
            drafts.compactMap { d in d.inPickerBlock ? d.category.map { (EmojiText.lookupKey(d.string), $0) } : nil },
            uniquingKeysWith: { a, _ in a })
        for i in drafts.indices {
            if drafts[i].category != nil {
                report.categorySources[drafts[i].inPickerBlock ? "pickerOrder" : "rule", default: 0] += 1
            } else {
                drafts[i].category = CategoryRules.byRule(drafts[i].string) { pickerCategoryByKey[EmojiText.lookupKey($0)] }
                report.categorySources["rule", default: 0] += 1
            }
        }

        // 4. Keywords: the search model's terms, heaviest first, minus the name's own words.
        var entries: [EmojiEntry] = []
        var usedStrings = Set<String>()
        for d in drafts {
            let name = clean(d.name)
            guard !name.isEmpty else { report.dropped.append("\(d.string) (no name)"); continue }
            var seen = Set(EmojiFold.words(of: name))
            var keywords: [String] = []
            func add(_ raw: String) {
                for word in EmojiFold.words(of: raw) where keywords.count < maxKeywords {
                    guard word.utf8.count >= 2, !stopWords.contains(word), seen.insert(word).inserted else { continue }
                    keywords.append(word)
                }
            }
            if let code = UnicodeEmoji.regionCode(ofFlag: d.string) { add(code) }
            if seen.contains("saint") { add("st") } // "st lucia" finds "Saint Lucia"
            for k in d.keywords { add(k) }
            for doc in d.docs { for (term, _) in terms[doc] ?? [] { add(term) } }
            if !keywords.isEmpty, d.docs.contains(where: { terms[$0] != nil }) { report.withKeywordsCount += 1 }
            if d.tone { report.toneCapableCount += 1 }
            if d.rank > 0 { report.rankedCount += 1 }
            usedStrings.insert(d.string)
            entries.append(EmojiEntry(string: d.string, name: name, category: d.category ?? .symbols,
                                      supportsSkinTone: d.tone, popularityRank: d.rank, keywords: keywords))
        }
        report.emojiCount = entries.count

        // 5. The curated text symbols. One whose name an emoji already has is
        // marked "(text)" so the two rows can be told apart ("down arrow").
        var usedNames = Set(entries.map(\.name))
        for var item in SymbolCatalog.items {
            if !usedNames.insert(item.name).inserted {
                item.name += " (text)"
                usedNames.insert(item.name)
            }
            guard item.string.count == 1, usedStrings.insert(item.string).inserted else {
                report.dropped.append("symbol \(item.string) (duplicate or not one grapheme cluster)"); continue
            }
            var seen = Set(EmojiFold.words(of: item.name))
            var keywords: [String] = []
            let unicodeNames = item.string.unicodeScalars.compactMap { $0.properties.name }
            for raw in item.keywords + unicodeNames {
                for word in EmojiFold.words(of: raw) where word.utf8.count >= 2 && !stopWords.contains(word) && seen.insert(word).inserted {
                    keywords.append(word)
                }
            }
            entries.append(EmojiEntry(string: item.string, name: item.name, category: item.category, keywords: keywords))
            report.symbolCount += 1
        }

        // Group by category, keeping source order inside each group.
        entries = EmojiCategory.allCases.flatMap { c in entries.filter { $0.category == c } }

        let metadata: [(String, String)] = [
            ("format", String(EmojiTable.formatVersion)),
            ("generator", "emojikit-generate"),
            ("os", clean(osDescription)),
            ("sources", report.used.isEmpty ? "unicode" : report.used.joined(separator: ",")),
            ("emoji", String(report.emojiCount)),
            ("symbols", String(report.symbolCount)),
        ]
        return Output(entries: entries, tableText: EmojiTable.render(entries: entries, metadata: metadata), report: report)
    }

    /// One line, no tabs, trimmed.
    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0 == "\t" || $0.isNewline }).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The Swift source file that embeds `tableText` in the EmojiKit library.
    public static func swiftSource(tableText: String) -> String {
        precondition(!tableText.contains("\"\"\"#"), "table text would end the string literal")
        return """
        // Generated by `swift run emojikit-generate`. Do not edit by hand.
        // See README.md ("Rebuilding the table") and Sources/EmojiTableBuilder.

        let bundledTableText: String = #\"\"\"
        \(tableText)
        \"\"\"#

        """
    }

    /// The macOS version string recorded in the table header.
    public static var currentOSDescription: String { ProcessInfo.processInfo.operatingSystemVersionString }
}
