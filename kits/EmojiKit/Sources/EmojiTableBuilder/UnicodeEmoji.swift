import Foundation
import EmojiKit

/// Emoji derived from Unicode properties alone: the fallback when the system
/// resources are missing, and the source of names for anything they leave
/// unnamed. Uses only the Swift standard library's Unicode tables and
/// Foundation's region names.
enum UnicodeEmoji {
    struct Item { let string: String; let name: String; let keywords: [String] }

    /// Single-scalar emoji, keycaps, country flags and the six fixed
    /// sequence flags. No other ZWJ sequences: Unicode properties cannot say
    /// which of those are real emoji.
    static func enumerate() -> [Item] {
        var items: [Item] = []
        for v in UInt32(0x80)...UInt32(0x1FAFF) {
            guard let s = Unicode.Scalar(v) else { continue }
            let p = s.properties
            guard p.isEmoji, !p.isEmojiModifier else { continue }
            if (0x1F1E6...0x1F1FF).contains(v) || (0x1F9B0...0x1F9B3).contains(v) { continue }
            guard let name = p.name else { continue }
            let string = p.isEmojiPresentation ? String(s) : String(s) + "\u{FE0F}"
            items.append(Item(string: string, name: name.lowercased(), keywords: []))
        }
        for c in "#*0123456789" {
            items.append(Item(string: "\(c)\u{FE0F}\u{20E3}", name: name(of: "\(c)\u{FE0F}\u{20E3}"), keywords: []))
        }
        let english = Locale(identifier: "en_US")
        for region in flagRegions {
            guard let country = english.localizedString(forRegionCode: region), country != region else { continue }
            items.append(Item(string: flag(region), name: "flag of \(country)", keywords: [region.lowercased()]))
        }
        for (string, name, keywords) in sequenceFlags {
            items.append(Item(string: string, name: name, keywords: keywords))
        }
        return items
    }

    /// The region codes that have an emoji flag (Unicode's RGI flag
    /// sequences): the ISO 3166-1 alpha-2 codes in use plus AC, CP, DG, EA,
    /// IC, TA, EU, UN and XK. Other two-letter regions Foundation can name
    /// (EZ, QO, ...) have no flag and would draw as two boxed letters.
    static let flagRegions: [String] = {
        let codes = """
            AC AD AE AF AG AI AL AM AO AQ AR AS AT AU AW AX AZ BA BB BD BE BF BG BH BI BJ BL BM BN BO BQ BR BS BT BV BW BY BZ \
            CA CC CD CF CG CH CI CK CL CM CN CO CP CQ CR CU CV CW CX CY CZ DE DG DJ DK DM DO DZ EA EC EE EG EH ER ES ET EU \
            FI FJ FK FM FO FR GA GB GD GE GF GG GH GI GL GM GN GP GQ GR GS GT GU GW GY HK HM HN HR HT HU IC ID IE IL IM IN IO IQ IR IS IT \
            JE JM JO JP KE KG KH KI KM KN KP KR KW KY KZ LA LB LC LI LK LR LS LT LU LV LY MA MC MD ME MF MG MH MK ML MM MN MO MP MQ MR MS MT MU MV MW MX MY MZ \
            NA NC NE NF NG NI NL NO NP NR NU NZ OM PA PE PF PG PH PK PL PM PN PR PS PT PW PY QA RE RO RS RU RW \
            SA SB SC SD SE SG SH SI SJ SK SL SM SN SO SR SS ST SV SX SY SZ TA TC TD TF TG TH TJ TK TL TM TN TO TR TT TV TW TZ \
            UA UG UM UN US UY UZ VA VC VE VG VI VN VU WF WS XK YE YT ZA ZM ZW
            """
        return codes.split(separator: " ").map(String.init)
    }()

    /// The flags that are fixed sequences and not regional-indicator pairs.
    static let sequenceFlags: [(String, String, [String])] = [
        ("\u{1F3F3}\u{FE0F}\u{200D}\u{1F308}", "rainbow flag", ["pride", "lgbt", "lgbtq"]),
        ("\u{1F3F3}\u{FE0F}\u{200D}\u{26A7}\u{FE0F}", "transgender flag", ["trans", "pride"]),
        ("\u{1F3F4}\u{200D}\u{2620}\u{FE0F}", "pirate flag", ["jolly", "roger", "skull"]),
        (tagFlag("gbeng"), "flag of England", ["england", "gb", "uk"]),
        (tagFlag("gbsct"), "flag of Scotland", ["scotland", "gb", "uk"]),
        (tagFlag("gbwls"), "flag of Wales", ["wales", "gb", "uk", "cymru"]),
    ]

    /// A subdivision flag: black flag, tag letters, cancel tag.
    static func tagFlag(_ subdivision: String) -> String {
        var view = String.UnicodeScalarView()
        view.append(Unicode.Scalar(0x1F3F4)!)
        for u in subdivision.unicodeScalars { if let s = Unicode.Scalar(0xE0000 + u.value) { view.append(s) } }
        view.append(Unicode.Scalar(0xE007F)!)
        return String(view)
    }

    static func flag(_ regionCode: String) -> String {
        var view = String.UnicodeScalarView()
        for u in regionCode.uppercased().unicodeScalars {
            if let s = Unicode.Scalar(0x1F1E6 + u.value - 0x41) { view.append(s) }
        }
        return String(view)
    }

    /// The two-letter region code of a flag made of regional indicators.
    static func regionCode(ofFlag string: String) -> String? {
        let scalars = Array(string.unicodeScalars)
        guard scalars.count == 2, scalars.allSatisfy({ (0x1F1E6...0x1F1FF).contains($0.value) }) else { return nil }
        return String(String.UnicodeScalarView(scalars.compactMap { Unicode.Scalar($0.value - 0x1F1E6 + 0x41) }))
    }

    /// A name built from Unicode scalar names, or "" if none can be built.
    static func name(of string: String) -> String {
        if let code = regionCode(ofFlag: string) {
            let country = Locale(identifier: "en_US").localizedString(forRegionCode: code) ?? code
            return "flag of \(country)"
        }
        let scalars = string.unicodeScalars.filter {
            $0.value != 0x200D && $0.value != 0xFE0F && $0.value != 0xFE0E && !(0x1F3FB...0x1F3FF).contains($0.value)
        }
        if scalars.last?.value == 0x20E3, let first = scalars.first, let n = first.properties.name {
            return "keycap " + n.lowercased()
        }
        return scalars.compactMap { $0.properties.name?.lowercased() }.joined(separator: ", ")
    }
}
