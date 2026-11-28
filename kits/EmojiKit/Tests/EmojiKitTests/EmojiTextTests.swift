import Testing
@testable import EmojiKit

@Suite struct EmojiTextTests {
    @Test func appliesToneAfterBase() {
        #expect(EmojiText.applying(.medium, to: "👍") == "👍🏽")
        #expect(EmojiText.applying(.dark, to: "👍🏻") == "👍🏿")
        #expect(EmojiText.applying(.none, to: "👍🏽") == "👍")
    }

    @Test func toneReplacesVariationSelector() {
        // "☝️" is U+261D U+FE0F; with a tone the selector must go.
        #expect(EmojiText.applying(.medium, to: "☝️") == "\u{261D}\u{1F3FD}")
        #expect(EmojiText.applying(.none, to: "\u{261D}\u{1F3FD}") == "\u{261D}\u{FE0F}")
        // Detective, man: U+1F575 U+FE0F ZWJ U+2642 U+FE0F.
        #expect(EmojiText.applying(.light, to: "🕵️‍♂️") == "\u{1F575}\u{1F3FB}\u{200D}\u{2642}\u{FE0F}")
        #expect(EmojiText.applying(.none, to: "\u{1F575}\u{1F3FB}\u{200D}\u{2642}\u{FE0F}") == "🕵️‍♂️")
    }

    @Test func tonesEveryPersonButNotTheJoiningHandshake() {
        let toned = EmojiText.applying(.mediumDark, to: "🧑‍🤝‍🧑")
        #expect(toned == "\u{1F9D1}\u{1F3FE}\u{200D}\u{1F91D}\u{200D}\u{1F9D1}\u{1F3FE}")
        #expect(toned.count == 1)
        #expect(EmojiText.applying(.none, to: toned) == "🧑‍🤝‍🧑")
        // The handshake alone does take a tone.
        #expect(EmojiText.applying(.light, to: "🤝") == "\u{1F91D}\u{1F3FB}")
    }

    @Test func leavesNonPeopleAlone() {
        for s in ["❤️", "🇫🇷", "🏳️‍🌈", "1️⃣", "abc", "", "—", "⌘", "🐻‍❄️"] {
            #expect(EmojiText.applying(.medium, to: s) == s)
            #expect(EmojiText.applying(.none, to: s) == s)
        }
    }

    @Test func readsTone() {
        #expect(EmojiText.skinTone(of: "👍") == .none)
        #expect(EmojiText.skinTone(of: "👍🏻") == .light)
        #expect(EmojiText.skinTone(of: "👍🏿") == .dark)
        #expect(EmojiText.skinTone(of: "🧑🏽‍🚀") == .medium)
        #expect(EmojiText.skinTone(of: "") == .none)
    }

    @Test func lookupKeyIgnoresToneAndSelectors() {
        #expect(EmojiText.lookupKey("👍🏽") == "👍")
        #expect(EmojiText.lookupKey("☺️") == "\u{263A}")
        #expect(EmojiText.lookupKey("\u{263A}\u{FE0E}") == "\u{263A}")
        #expect(EmojiText.lookupKey("🏽") == "")
        #expect(EmojiText.lookupKey("") == "")
    }

    @Test func strayModifiersAndJoinersDoNotTrap() {
        for s in ["🏽", "\u{200D}", "\u{FE0F}", "🏽🏽🏽", "\u{200D}\u{200D}👍", "👍\u{200D}", "\u{FE0F}👍\u{FE0F}\u{FE0F}"] {
            for tone in EmojiSkinTone.allCases { _ = EmojiText.applying(tone, to: s) }
            _ = EmojiText.lookupKey(s)
            _ = EmojiText.skinTone(of: s)
        }
        #expect(EmojiText.applying(.medium, to: "🏽") == "")
    }

    @Test func modifierScalars() {
        #expect(EmojiSkinTone.none.modifier == nil)
        #expect(EmojiSkinTone.light.modifier?.value == 0x1F3FB)
        #expect(EmojiSkinTone.dark.modifier?.value == 0x1F3FF)
        #expect(EmojiSkinTone.allCases.count == 6)
    }

    @Test func foldsWords() {
        #expect(EmojiFold.words(of: "Thumbs Up") == ["thumbs", "up"])
        #expect(EmojiFold.words(of: ":thumbs_up:") == ["thumbs", "up"])
        #expect(EmojiFold.words(of: "one o'clock") == ["one", "oclock"])
        #expect(EmojiFold.words(of: "one o’clock") == ["one", "oclock"])
        #expect(EmojiFold.words(of: "flag of Côte d’Ivoire") == ["flag", "of", "cote", "divoire"])
        #expect(EmojiFold.words(of: "São Tomé & Príncipe") == ["sao", "tome", "and", "principe"])
        #expect(EmojiFold.words(of: "  --  ") == [])
        #expect(EmojiFold.words(of: "") == [])
        #expect(EmojiFold.words(of: "left arrow (text)") == ["left", "arrow", "text"])
    }
}
