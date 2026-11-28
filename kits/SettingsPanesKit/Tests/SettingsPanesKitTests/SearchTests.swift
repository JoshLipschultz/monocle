import Foundation
import Testing
@testable import SettingsPanesKit

@Suite struct SearchTests {
    let catalog = SettingsPaneCatalog.bundled

    func top(_ query: String) -> SettingsDestination? { catalog.search(query).first?.destination }

    @Test(arguments: [
        ("bluetooth", "com.apple.BluetoothSettings"),
        ("displays", "com.apple.Displays-Settings.extension"),
        ("wifi", "com.apple.wifi-settings-extension"),
        ("wi-fi", "com.apple.wifi-settings-extension"),
        ("Wi‑Fi", "com.apple.wifi-settings-extension"),  // U+2011, as macOS spells it
        ("WI FI", "com.apple.wifi-settings-extension"),
        ("keyboard", "com.apple.Keyboard-Settings.extension"),
        ("privacy", "com.apple.settings.PrivacySecurity.extension"),
        ("login items", "com.apple.LoginItems-Settings.extension"),
        ("software update", "com.apple.Software-Update-Settings.extension"),
        ("accessibility", "com.apple.Accessibility-Settings.extension"),
        ("sound", "com.apple.Sound-Settings.extension"),
        ("network", "com.apple.Network-Settings.extension"),
        ("general", "com.apple.systempreferences.GeneralSettings"),
        ("battery", "com.apple.Battery-Settings.extension"),
        ("trackpad", "com.apple.Trackpad-Settings.extension"),
        ("focus", "com.apple.Focus-Settings.extension"),
        ("siri", "com.apple.Siri-Settings.extension"),
        ("passwords", "com.apple.Passwords-Settings.extension"),
        ("wallet & apple pay", "com.apple.WalletSettingsExtension"),
        ("Wallet & Apple\u{A0}Pay", "com.apple.WalletSettingsExtension"),
    ])
    func paneNames(query: String, expected: String) {
        #expect(top(query)?.id == expected, "\(query) → \(titles(catalog.search(query)))")
    }

    @Test(arguments: [
        ("energy saver", "com.apple.Battery-Settings.extension"),
        ("security & privacy", "com.apple.settings.PrivacySecurity.extension"),
        ("system preferences", "com.apple.systempreferences.GeneralSettings"),
        ("universal access", "com.apple.Accessibility-Settings.extension"),
        ("dock", "com.apple.Desktop-Settings.extension"),
        ("mission control", "com.apple.Desktop-Settings.extension"),
        ("desktop & screen saver", "com.apple.Wallpaper-Settings.extension"),
        ("apple id", "com.apple.systempreferences.AppleIDSettings"),
        ("profiles", "com.apple.Profiles-Settings.extension"),
        ("do not disturb", "com.apple.Focus-Settings.extension"),
        ("control center", "com.apple.ControlCenter-Settings.extension"),
        ("print & fax", "com.apple.Print-Scan-Settings.extension"),
        ("apple intelligence", "com.apple.Siri-Settings.extension"),
        ("startup items", "com.apple.LoginItems-Settings.extension"),
    ])
    func oldNamesAndSynonyms(query: String, expected: String) {
        #expect(top(query)?.id == expected, "\(query) → \(titles(catalog.search(query)))")
    }

    @Test(arguments: [
        ("full disk access", "Privacy_AllFiles"),
        ("fda", "Privacy_AllFiles"),
        ("disk access", "Privacy_AllFiles"),
        ("input monitoring", "Privacy_ListenEvent"),
        ("automation", "Privacy_Automation"),
        ("files and folders", "Privacy_FilesAndFolders"),
        ("files & folders", "Privacy_FilesAndFolders"),
        ("screen recording", "Privacy_ScreenCapture"),
        ("privacy camera", "Privacy_Camera"),
        ("privacy accessibility", "Privacy_Accessibility"),
        ("filevault", "FileVault"),
        ("firewall", "Firewall"),
        ("ssh", "Services_RemoteLogin"),
        ("night shift", "nightShiftSection"),
        ("voiceover", "AX_VOICEOVER_ENABLED"),
        ("downtime", "path=downtime"),
        ("icloud", "icloud"),
        ("text replacements", "TextReplacements"),
    ])
    func subPages(query: String, anchor: String) {
        #expect(top(query)?.anchor == anchor, "\(query) → \(titles(catalog.search(query)))")
    }

    @Test func aPaneOutranksSectionsWithTheSameWord() {
        // "bluetooth": the pane, then Privacy › Bluetooth and Sharing › Bluetooth Sharing.
        let bluetooth = catalog.search("bluetooth", limit: 5)
        #expect(bluetooth.first?.destination.kind == .pane)
        #expect(bluetooth.contains { $0.destination.anchor == "Privacy_Bluetooth" })
        #expect(bluetooth.contains { $0.destination.anchor == "Services_BluetoothSharing" })
        // "accessibility": the pane ahead of Privacy › Accessibility.
        let accessibility = catalog.search("accessibility", limit: 3)
        #expect(accessibility.map(\.destination.id).prefix(2) == [
            "com.apple.Accessibility-Settings.extension",
            "com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        ])
        // "privacy": the pane first, its sections after.
        let privacy = catalog.search("privacy", limit: 40)
        #expect(privacy.first?.destination.kind == .pane)
        #expect(privacy.count > 20)
        // "keyboard": the pane ahead of Accessibility › Keyboard.
        #expect(catalog.search("keyboard").first?.destination.kind == .pane)
    }

    /// The top row must not flip between a pane and a same-named section while typing.
    @Test func typingAPaneNameKeepsThePaneOnTop() {
        for (word, pane) in [
            ("displays", "com.apple.Displays-Settings.extension"),
            ("bluetooth", "com.apple.BluetoothSettings"),
            ("keyboard", "com.apple.Keyboard-Settings.extension"),
            ("accessibility", "com.apple.Accessibility-Settings.extension"),
            ("privacy", "com.apple.settings.PrivacySecurity.extension"),
            ("focus", "com.apple.Focus-Settings.extension"),
        ] {
            for length in 4...word.count {
                let query = String(word.prefix(length))
                #expect(top(query)?.id == pane, "\(query) → \(titles(catalog.search(query)))")
            }
        }
        // A pane matched exactly by a keyword beats a section titled exactly that.
        #expect(top("display")?.id == "com.apple.Displays-Settings.extension")
        #expect(top("audio")?.id == "com.apple.Sound-Settings.extension")
        #expect(top("security")?.id == "com.apple.settings.PrivacySecurity.extension")
        // Where no pane carries the word, the section wins.
        #expect(top("microphone")?.anchor == "Privacy_Microphone")
        #expect(top("extensions")?.anchor == "ExtensionItems")
        #expect(top("resolution")?.anchor == "resolutionSection")
        #expect(top("gatekeeper")?.anchor == "Security")
        #expect(top("dictation")?.anchor == "Dictation")
        #expect(top("open at login")?.anchor == "startupItemsPref")
    }

    @Test func partialTyping() {
        #expect(top("blu")?.id == "com.apple.BluetoothSettings")
        #expect(top("disp")?.id == "com.apple.Displays-Settings.extension")
        #expect(top("priv sec")?.id == "com.apple.settings.PrivacySecurity.extension")
        #expect(top("soft")?.id == "com.apple.Software-Update-Settings.extension")
        #expect(top("softwareupdate")?.id == "com.apple.Software-Update-Settings.extension")
        #expect(titles(catalog.search("su", limit: 30)).contains("Software Update"))  // initials
        #expect(top("update")?.id == "com.apple.Software-Update-Settings.extension")  // later word
        #expect(titles(catalog.search("tooth")).contains("Bluetooth"))  // substring, 3+ letters
        #expect(catalog.search("oo").isEmpty)  // too short for a substring match
    }

    @Test func scoresAreOrderedAndLimited() {
        let all = catalog.search("s", limit: 1000)
        #expect(all.count > 10)
        #expect(zip(all, all.dropFirst()).allSatisfy { $0.score >= $1.score })
        #expect(Set(all.map(\.destination.id)).count == all.count)
        #expect(catalog.search("s", limit: 3).map(\.destination.id) == all.prefix(3).map(\.destination.id))
        #expect(catalog.search("s", limit: 0).isEmpty)
        #expect(catalog.search("s", limit: -4).isEmpty)
    }

    @Test func degenerateQueries() {
        for query in ["", " ", "   \t\n", "&", "---", "!!!", "\u{2011}", "\u{0}", "🙂", "zzzzqqq"] {
            #expect(catalog.search(query).isEmpty, "\(query.debugDescription)")
        }
        // Very long and odd input neither crashes nor matches.
        #expect(catalog.search(String(repeating: "bluetooth ", count: 500)).isEmpty)
        #expect(catalog.search(String(repeating: "é", count: 5000)).isEmpty)
        #expect(catalog.search(String(repeating: "a", count: 95) + "bcd").isEmpty)
        // Case, surrounding noise and diacritics do not matter.
        #expect(top("  BLUETOOTH!! ")?.id == "com.apple.BluetoothSettings")
        #expect(top("Blüetooth")?.id == "com.apple.BluetoothSettings")
        #expect(top("ｂｌｕｅｔｏｏｔｈ")?.id == "com.apple.BluetoothSettings")  // full-width
    }

    @Test func foldingRules() {
        func fold(_ s: String) -> String { String(decoding: TextFolding.folded(s), as: UTF8.self) }
        #expect(fold("Wi‑Fi") == "wi fi")
        #expect(fold("Privacy & Security") == "privacy security")
        #expect(fold("  --Touch ID  &  Password-- ") == "touch id password")
        #expect(fold("Apple\u{A0}Pay") == "apple pay")
        #expect(fold("") == "")
        #expect(fold("&&&") == "")
        #expect(fold("Café 24-Hour") == "cafe 24 hour")
        #expect(fold("設定 パネル") == "設定 パネル")
    }

    @Test func nonLatinTitlesAreSearchable() throws {
        let pane = try #require(SettingsDestination(
            paneIdentifier: "com.example.pane", title: "Réglages Système", keywords: ["設定"],
            provenance: .scannedExtension))
        let small = SettingsPaneCatalog(destinations: [pane])
        #expect(small.search("reglages").count == 1)
        #expect(small.search("SYSTÈME").count == 1)
        #expect(small.search("設定").count == 1)
        #expect(small.search("設").count == 1)
        #expect(small.search("定").count == 1)  // substring: three UTF-8 bytes
    }
}
