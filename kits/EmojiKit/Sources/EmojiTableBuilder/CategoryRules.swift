import EmojiKit

/// Category assignment.
///
/// The system resources carry no category field. What they do carry is
/// order: the first block of `emojimeta.dat` is in the picker's order, so the
/// position of eight anchor emoji splits that block into the picker's groups.
/// Everything outside that block (emoji added since, and the whole table in
/// the Unicode fallback) is assigned by the hand-written rules below. They
/// are best effort, not a system fact.
enum CategoryRules {
    typealias C = EmojiCategory

    /// First emoji of each picker group, in picker order.
    static let anchors: [(String, C)] = [
        ("😀", .smileysAndPeople), ("🐶", .animalsAndNature), ("🍏", .foodAndDrink), ("⚽", .activity),
        ("🚗", .travelAndPlaces), ("⌚", .objects), ("❤", .symbols), ("🇦🇩", .flags),
    ]

    /// People whose emoji belong with sports rather than with people.
    private static let activityPeople: Set<UInt32> = [
        0x26F7, 0x26F9, 0x1F3C2, 0x1F3C4, 0x1F3C7, 0x1F3CA, 0x1F3CB, 0x1F3CC, 0x1F6A3, 0x1F6B4, 0x1F6B5,
        0x1F938, 0x1F939, 0x1F93A, 0x1F93C, 0x1F93D, 0x1F93E, 0x1F9D7, 0x1F9D8,
    ]
    private static let flagStarts: Set<UInt32> = [0x1F3F3, 0x1F3F4, 0x1F3C1, 0x1F6A9, 0x1F38C]
    private static let personScalars: Set<UInt32> = [0x1F466, 0x1F467, 0x1F468, 0x1F469, 0x1F9D1, 0x1F9D2, 0x1F9D3]

    /// Rules that override picker order too (flags and sports people are
    /// scattered in the old order). Nil if none applies.
    static func structural(_ string: String) -> C? {
        let scalars = Array(string.unicodeScalars)
        guard let first = scalars.first else { return nil }
        if (0x1F1E6...0x1F1FF).contains(first.value) || flagStarts.contains(first.value) { return .flags }
        if activityPeople.contains(first.value) { return .activity }
        return nil
    }

    /// Rules for emoji outside the picker-ordered block.
    /// `firstScalarCategory` gives the category of a single-scalar emoji that
    /// is in the block, so "🍋‍🟩" follows "🍋".
    static func byRule(_ string: String, firstScalarCategory: (String) -> C?) -> C {
        if let c = structural(string) { return c }
        let scalars = Array(string.unicodeScalars)
        let first = scalars[0]
        if scalars.contains(where: { personScalars.contains($0.value) }) || first.properties.isEmojiModifierBase {
            return .smileysAndPeople
        }
        if scalars.count > 1, let c = firstScalarCategory(String(first)) { return c }
        return byRange(first.value)
    }

    static func byRange(_ v: UInt32) -> C {
        for (lo, hi, c) in ranges where v >= lo && v <= hi { return c }
        return v >= 0x1F000 ? .objects : .symbols
    }

    /// First match wins, so exceptions come before the range they sit in.
    private static let ranges: [(UInt32, UInt32, C)] = [
        // Hearts and coloured shapes living in other blocks.
        (0x1F90D, 0x1F90E, .symbols), (0x1F9E1, 0x1F9E1, .symbols), (0x1F5A4, 0x1F5A4, .symbols),
        (0x1FA75, 0x1FA77, .symbols), (0x1F493, 0x1F49F, .symbols), (0x1F7E0, 0x1F7F0, .symbols),
        // U+1F90C-1F9FF: Supplemental Symbols and Pictographs.
        (0x1F93A, 0x1F93A, .activity), (0x1F93C, 0x1F93F, .activity), (0x1F940, 0x1F940, .animalsAndNature),
        (0x1F941, 0x1F941, .activity), (0x1F942, 0x1F944, .foodAndDrink), (0x1F945, 0x1F945, .activity),
        (0x1F947, 0x1F94F, .activity), (0x1F950, 0x1F96F, .foodAndDrink), (0x1F90C, 0x1F93B, .smileysAndPeople),
        (0x1F970, 0x1F97F, .smileysAndPeople),
        (0x1F9AA, 0x1F9AA, .foodAndDrink), (0x1F9AF, 0x1F9AF, .objects), (0x1F980, 0x1F9AE, .animalsAndNature),
        (0x1F9BC, 0x1F9BD, .travelAndPlaces), (0x1F9B4, 0x1F9BF, .smileysAndPeople),
        (0x1F9C0, 0x1F9CB, .foodAndDrink), (0x1F9CC, 0x1F9E6, .smileysAndPeople),
        (0x1F9E9, 0x1F9E9, .activity), (0x1F9ED, 0x1F9ED, .travelAndPlaces), (0x1F9E7, 0x1F9FF, .objects),
        // U+1FA70-1FAFF: Symbols and Pictographs Extended-A.
        (0x1FA70, 0x1FA74, .smileysAndPeople), (0x1FA78, 0x1FA7C, .objects),
        (0x1FA80, 0x1FA8A, .activity), (0x1FA8E, 0x1FA8F, .objects),
        (0x1FA90, 0x1FA90, .travelAndPlaces), (0x1FA95, 0x1FA95, .activity), (0x1FA96, 0x1FA96, .smileysAndPeople),
        (0x1FA97, 0x1FA98, .activity), (0x1FAA8, 0x1FAA8, .animalsAndNature), (0x1FAAF, 0x1FAAF, .symbols),
        (0x1FA91, 0x1FAAE, .objects),
        (0x1FAB0, 0x1FABF, .animalsAndNature),
        (0x1FAC0, 0x1FAC8, .smileysAndPeople), (0x1FACD, 0x1FACF, .animalsAndNature),
        (0x1FAD0, 0x1FADE, .foodAndDrink), (0x1FADF, 0x1FADF, .objects),
        (0x1FAEF, 0x1FAEF, .symbols), (0x1FAE7, 0x1FAE7, .objects), (0x1FAE0, 0x1FAEE, .smileysAndPeople), (0x1FAF0, 0x1FAF8, .smileysAndPeople),
        // U+1F680-1F6FF: Transport and Map Symbols.
        (0x1F6D0, 0x1F6D1, .symbols), (0x1F6D2, 0x1F6D2, .objects), (0x1F6D7, 0x1F6D7, .objects),
        (0x1F6D8, 0x1F6D8, .animalsAndNature), (0x1F6DC, 0x1F6DC, .symbols), (0x1F6D5, 0x1F6DF, .travelAndPlaces),
        (0x1F6CB, 0x1F6CF, .objects), (0x1F680, 0x1F6C5, .travelAndPlaces), (0x1F6E0, 0x1F6FC, .travelAndPlaces),
        // Older blocks: only reached in the Unicode fallback, so these are coarse.
        (0x1F600, 0x1F64F, .smileysAndPeople),
        (0x1F300, 0x1F32C, .animalsAndNature), (0x1F32D, 0x1F32F, .foodAndDrink),
        (0x1F330, 0x1F344, .animalsAndNature), (0x1F345, 0x1F37F, .foodAndDrink),
        (0x1F380, 0x1F393, .objects), (0x1F396, 0x1F3D3, .activity), (0x1F3D4, 0x1F3F0, .travelAndPlaces),
        (0x1F3F5, 0x1F3FA, .objects),
        (0x1F400, 0x1F43F, .animalsAndNature), (0x1F440, 0x1F4AA, .smileysAndPeople), (0x1F4AB, 0x1F4FF, .objects),
        (0x1F500, 0x1F53D, .symbols), (0x1F549, 0x1F54E, .symbols), (0x1F550, 0x1F567, .symbols),
        (0x1F57A, 0x1F57A, .smileysAndPeople), (0x1F590, 0x1F596, .smileysAndPeople),
        (0x1F5FB, 0x1F5FF, .travelAndPlaces), (0x1F56F, 0x1F5FA, .objects),
        (0x1F004, 0x1F0CF, .activity), (0x1F170, 0x1F251, .symbols),
        (0x2600, 0x2604, .animalsAndNature), (0x231A, 0x231B, .objects), (0x2328, 0x2328, .objects),
        (0x26BD, 0x26BE, .activity), (0x2708, 0x2708, .travelAndPlaces),
    ]
}
