import Foundation
import Testing
@testable import SettingsPanesKit

// Adversarial review, 28 Nov 2026. Every test in this file failed against the
// kit as first delivered; each one pins a defect described in the review and
// now passes. Two were adjusted after the review, with the reason stated at
// the test: the Battery icon type and the Headphones title (both in section
// 5). Nothing here opens a URL, launches anything or reads outside /System
// and the fakes.

private let privacyPane = "com.apple.settings.PrivacySecurity.extension"

private func describe(_ matches: [SettingsMatch]) -> String {
    matches.prefix(4).map { "\($0.destination.title) [\($0.destination.subtitle)] \($0.score)" }.joined(separator: " | ")
}

private func folded(_ text: String) -> String {
    String(decoding: TextFolding.folded(text), as: UTF8.self)
}

// MARK: - 1. "and" for "&", and other ordinary words, wipe out every result

@Suite struct AdversarialNoiseWordTests {
    let catalog = SettingsPaneCatalog.bundled

    /// Twelve pane titles are "X & Y". Typing the name the way it is spoken
    /// ("privacy and security") returns NOTHING, including the brief's own
    /// old name "Security & Privacy" spelled out.
    @Test(arguments: [
        ("privacy and security", "com.apple.settings.PrivacySecurity.extension"),
        ("security and privacy", "com.apple.settings.PrivacySecurity.extension"),
        ("date and time", "com.apple.Date-Time-Settings.extension"),
        ("users and groups", "com.apple.Users-Groups-Settings.extension"),
        ("desktop and dock", "com.apple.Desktop-Settings.extension"),
        ("language and region", "com.apple.Localization-Settings.extension"),
        ("printers and scanners", "com.apple.Print-Scan-Settings.extension"),
        ("touch id and password", "com.apple.Touch-ID-Settings.extension"),
        ("wallet and apple pay", "com.apple.WalletSettingsExtension"),
        ("airdrop and continuity", "com.apple.AirDrop-Handoff-Settings.extension"),
        ("login items and extensions", "com.apple.LoginItems-Settings.extension"),
    ])
    func ampersandSpelledAsAnd(query: String, expected: String) {
        let hits = catalog.search(query)
        #expect(hits.first?.destination.id == expected, "\"\(query)\" → \(describe(hits))")
    }

    /// Half-typed: the pane is on top at "privacy", then "privacy and" swaps
    /// it for Files and Folders and "privacy and s" empties the list.
    @Test(arguments: ["privacy and", "privacy and s", "privacy and sec", "users a", "users and", "users and g"])
    func typingAndKeepsThePaneOnTop(query: String) {
        let hits = catalog.search(query)
        let expected = query.hasPrefix("privacy") ? privacyPane : "com.apple.Users-Groups-Settings.extension"
        #expect(hits.first?.destination.id == expected, "\"\(query)\" → \(describe(hits))")
    }

    /// In a launcher that also lists apps and files, "bluetooth settings" is
    /// the natural way to say "the settings pane, not the app". One extra
    /// ordinary word returns nothing at all.
    @Test(arguments: [
        ("bluetooth settings", "com.apple.BluetoothSettings"),
        ("sound settings", "com.apple.Sound-Settings.extension"),
        ("keyboard preferences", "com.apple.Keyboard-Settings.extension"),
    ])
    func trailingSettingsWord(query: String, expected: String) {
        let hits = catalog.search(query)
        #expect(hits.first?.destination.id == expected, "\"\(query)\" → \(describe(hits))")
    }
}

// MARK: - 2. Ranking: an unrelated pane's keyword beats the thing being typed

@Suite struct AdversarialRankingTests {
    let catalog = SettingsPaneCatalog.bundled

    /// When some destination's TITLE starts with what was typed, the top row
    /// should be one of those. Instead any pane whose *keyword* starts with
    /// the text wins (pane bonus 80 > keyword penalty 60):
    /// "autom" → Users & Groups ("Automatic Login") above Automation,
    /// "fil" → VPN ("Filters & Proxies") above FileVault / File Sharing / Files and Folders,
    /// "voice" → Siri ("Voice Assistant") above VoiceOver / Voice Control,
    /// "pointer" → Mouse ("Pointer Speed") above Pointer Control,
    /// "media" → Apple Account ("Media & Purchases") above Media Sharing,
    /// "ext" → Displays ("External Display") above Extensions,
    /// "cal" → Internet Accounts ("CalDAV") above Calendars.
    @Test(arguments: ["autom", "automat", "fil", "voice", "pointer", "media", "ext", "cal", "sid", "fir"])
    func aTitlePrefixBeatsAnotherPanesKeywordPrefix(query: String) {
        let withTitlePrefix = catalog.destinations.filter { folded($0.title).hasPrefix(query) }
        #expect(!withTitlePrefix.isEmpty, "test premise: some title starts with \(query)")
        let hits = catalog.search(query)
        let top = hits.first?.destination
        #expect(top.map { folded($0.title).hasPrefix(query) } == true, "\"\(query)\" → \(describe(hits))")
    }

    /// The brief names Privacy › Files and Folders. Typing its first word,
    /// "files", puts Sharing › File Sharing on top: the compact-form prefix
    /// test lets "files" run across the word break of "file sharing", and the
    /// shorter key then wins on length.
    @Test func aWholeFirstWordBeatsAMatchThatStraddlesAWordBreak() {
        let hits = catalog.search("files")
        #expect(hits.first?.destination.anchor == "Privacy_FilesAndFolders", "\"files\" → \(describe(hits))")
    }

    /// Once a pane has reached the top row while its own title is being
    /// typed, typing more of that title must not take the row away again.
    /// It does for four panes: "scree" Screen Time → "screen" Displays →
    /// "screen t" Screen Time; "tim" Time Machine → "time" Date & Time;
    /// "interne" Internet Accounts → "internet" Network; "backgroun" →
    /// "background" Wallpaper. (An exact keyword on another pane scores
    /// 1000 - 60 + 80, above any title prefix at 900 + 80.)
    @Test func typingAPaneTitleNeverLosesTheTopRowOnceWon() {
        var violations: [String] = []
        for pane in catalog.panes {
            let characters = Array(pane.title)
            var won = false
            for length in 1...characters.count {
                let query = String(characters.prefix(length))
                let top = catalog.search(query, limit: 1).first?.destination
                if top?.id == pane.id {
                    won = true
                } else if won {
                    violations.append("\(pane.title): \"\(query)\" → \(top?.title ?? "nothing")")
                }
            }
        }
        #expect(violations.isEmpty, "\(violations)")
    }
}

// MARK: - 3. Refresh trusts a scan that says it could not read things

@Suite struct AdversarialRefreshTests {
    let catalog = SettingsPaneCatalog.bundled

    /// `refreshed(with:)` never looks at `scan.issues`. Its documentation
    /// says an unreadable folder "changes nothing", but that only holds when
    /// the scan is completely empty: one unreadable directory plus one
    /// readable bundle strips 143 of the 144 destinations.
    @Test func anUnreadableDirectoryDoesNotStripTheCatalogue() {
        var reader = FakeReader()
        reader.addExtension(
            directory: "/readable", name: "Bluetooth.appex", identifier: "com.apple.BluetoothSettings",
            loctableName: "Bluetooth")
        let scan = SettingsExtensionScanner(reader: reader, directories: ["/unreadable", "/readable"]).scan()
        #expect(scan.issues == [SettingsScanIssue(path: "/unreadable", reason: .unreadableDirectory)])
        let refresh = catalog.refreshed(with: scan)
        #expect(refresh.removed.isEmpty, "removed \(refresh.removed.count) of \(catalog.destinations.count) destinations")
        #expect(refresh.catalog.destination(id: "\(privacyPane)?Privacy_AllFiles") != nil)
    }

    /// A bundle whose Info.plist could not be read is reported as an issue,
    /// not as "not installed". Refresh removes the pane anyway (the Passwords
    /// pane, reached through an .appexlist into a cryptex, is the realistic
    /// case), although for anchors the same code keeps rows when it has "no
    /// evidence either way".
    @Test func anUnreadableBundleIsNotTreatedAsAnUninstalledPane() {
        var reader = FakeReader()
        for (index, pane) in catalog.panes.enumerated() {
            reader.addExtension(
                name: "Pane\(index).appex", identifier: pane.paneIdentifier,
                attributes: [
                    "allowsXAppleSystemPreferencesURLScheme": true,
                    "scenes": ["icloud": [:] as [String: Any]],
                ],
                loctableName: pane.title)
        }
        let bluetoothIndex = catalog.panes.firstIndex { $0.id == "com.apple.BluetoothSettings" }!
        reader.files["/ext/Pane\(bluetoothIndex).appex/Contents/Info.plist"] = Data("truncated".utf8)
        let scan = SettingsExtensionScanner(reader: reader, directories: ["/ext"]).scan()
        #expect(scan.issues.map(\.reason) == [.unreadableInfoPlist])
        let refresh = catalog.refreshed(with: scan)
        #expect(refresh.removed.isEmpty, "\(refresh.removed)")
        #expect(refresh.catalog.search("bluetooth").first?.destination.id == "com.apple.BluetoothSettings")
    }

    /// `added` is documented as the ids added. A scan result built by hand
    /// (the type has a public initialiser "for scanners written elsewhere")
    /// with a repeated identifier reports the same id twice.
    @Test func refreshReportsEachAddedPaneOnce() {
        var extensions = catalog.panes.map {
            ScannedSettingsExtension(identifier: $0.paneIdentifier, displayName: $0.title, scenes: ["icloud"])
        }
        extensions.append(ScannedSettingsExtension(identifier: "com.example.new", displayName: "New"))
        extensions.append(ScannedSettingsExtension(identifier: "com.example.new", displayName: "New Again"))
        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: extensions))
        #expect(refresh.added == ["com.example.new"])
    }

    /// A catalogue the app filtered down to sections (the public initialiser
    /// allows it) loses a section the scan positively confirms, and gains the
    /// parent pane as a "new" scanned extension instead.
    @Test func aSectionTheScanConfirmsSurvivesWithoutItsPaneRow() throws {
        let fullDisk = try #require(catalog.destination(id: "\(privacyPane)?Privacy_AllFiles"))
        let sectionsOnly = SettingsPaneCatalog(destinations: [fullDisk])
        let scan = SettingsScanResult(extensions: [
            ScannedSettingsExtension(
                identifier: privacyPane, displayName: "Privacy & Security", anchors: [.init(key: "Privacy_AllFiles")])
        ])
        let refresh = sectionsOnly.refreshed(with: scan)
        #expect(refresh.removed.isEmpty, "\(refresh.removed)")
        #expect(refresh.catalog.destination(id: fullDisk.id) != nil)
    }
}

// MARK: - 4. Per-keystroke cost is not independent of query length

@Suite(.serialized) struct AdversarialCostTests {
    /// README and the doc comment of `search` say the cost is "independent of
    /// query length". The fold pass walks the whole query even though only
    /// the first 96 folded bytes are kept, so a pasted megabyte costs every
    /// later keystroke a full pass (about 40-50 ms in a debug build here,
    /// against under 1 ms for a normal query). A ratio is asserted, not a time.
    @Test func costDoesNotGrowWithQueryLength() {
        let catalog = SettingsPaneCatalog.bundled
        let clock = ContinuousClock()
        var sink = 0
        func cost(_ query: String, rounds: Int) -> Duration {
            sink += catalog.search(query).count  // warm up
            var best = Duration.seconds(1000)
            for _ in 0..<rounds {
                let elapsed = clock.measure { sink += catalog.search(query).count }
                if elapsed < best { best = elapsed }
            }
            return best
        }
        let short = cost("zzzz", rounds: 200)  // the slowest ordinary query: no early exit anywhere
        let pastedPunctuation = cost(String(repeating: "-", count: 1_000_000), rounds: 5)
        let pastedText = cost(String(repeating: "bluetooth ", count: 100_000), rounds: 5)
        print("[SettingsPanesKit][review] search cost: 4-byte query \(short), 1 MB of punctuation \(pastedPunctuation), 1 MB of text \(pastedText)")
        #expect(sink >= 0)
        #expect(pastedPunctuation < short * 10, "1 MB of punctuation: \(pastedPunctuation) vs \(short)")
        #expect(pastedText < short * 10, "1 MB of text: \(pastedText) vs \(short)")
    }
}

// MARK: - 5. On this Mac: what the existing suite's `if let`s hide

private let reviewIsMacOS27WithExtensions: Bool = {
    var isDirectory: ObjCBool = false
    return ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
        && FileManager.default.fileExists(
            atPath: SettingsExtensionScanner.systemExtensionDirectory, isDirectory: &isDirectory)
        && isDirectory.boolValue
}()

@Suite(.enabled(if: reviewIsMacOS27WithExtensions, "needs macOS 27 and /System/Library/ExtensionKit/Extensions"))
struct AdversarialOnThisMacTests {
    static let scan = SettingsExtensionScanner().scan()

    /// The existing icon test binds both sides with `if let`, so it passes
    /// when the scanner returns no icon type at all. Battery's bundled
    /// `com.apple.graphic-icon.battery` is not in `CFBundleIcons` (where the
    /// README says icon types come from and the only place the scanner
    /// looks) but in `representations › sidebar-iconUTTypeIdentifier`.
    ///
    /// Adjusted after the review: the test asked for `graphicIconType ==
    /// bundled` for every pane. Battery's Info.plist lists two sidebar icon
    /// types (`…energy`, `…battery`) chosen by a power-source predicate that
    /// cannot be evaluated with Foundation alone, so a single scanned value
    /// would be right on a laptop and wrong on a desktop, or the reverse. The
    /// scanner now reports both in `sidebarIconTypes` and leaves
    /// `graphicIconType` nil when they differ; the bundled value must be the
    /// single type or one of the listed ones. Nothing is bound with `if let`.
    @Test func everyBundledGraphicIconTypeIsReportedByTheScanner() {
        let byID = Dictionary(uniqueKeysWithValues: Self.scan.extensions.map { ($0.identifier, $0) })
        for pane in SettingsPaneCatalog.bundled.panes {
            guard let bundled = pane.graphicIconType else { continue }
            let scanned = byID[pane.paneIdentifier]
            let reported = (scanned?.graphicIconType).map { [$0] } ?? scanned?.sidebarIconTypes ?? []
            #expect(reported.contains(bundled), "\(pane.title): scanner found \(reported)")
        }
        let battery = byID["com.apple.Battery-Settings.extension"]
        #expect(battery?.sidebarIconTypes == ["com.apple.graphic-icon.energy", "com.apple.graphic-icon.battery"])
        #expect(battery?.graphicIconType == nil)
    }

    /// README: pane titles are "the English CFBundleDisplayName from
    /// InfoPlist.loctable, or the Info.plist where there is no table".
    /// No existing test compares a title with the Mac. For Battery the
    /// scanner's best name is the internal "PowerPreferences" (its
    /// sidebar-name keys are unresolved and skipped), so a refresh on a Mac
    /// whose table lacked the row would add a pane called PowerPreferences.
    ///
    /// Adjusted after the review: the Headphones row the review asked for is
    /// exempt, and only that row. Its bundle carries no English name at all
    /// (InfoPlist.loctable and Localizable.loctable have no `en` table, the
    /// Info.plist says "HeadphoneSettingsExtension"; the sidebar shows the
    /// connected device's name), so the title is curated from the bundle's
    /// search-terms file name, which is asserted here instead.
    @Test func everyBundledPaneTitleIsANameTheScannerFinds() {
        let byID = Dictionary(uniqueKeysWithValues: Self.scan.extensions.map { ($0.identifier, $0) })
        let headphones = "com.apple.HeadphoneSettings"
        #expect(byID[headphones]?.displayNameIsLocalized == false)
        #expect(FileManager.default.fileExists(
            atPath: (byID[headphones]?.bundlePath ?? "") + "/Contents/Resources/en.lproj/Headphones.searchTerms"))
        for pane in SettingsPaneCatalog.bundled.panes where pane.paneIdentifier != headphones {
            guard let scanned = byID[pane.paneIdentifier] else { continue }
            let names = ([scanned.displayName] + scanned.alternateNames).map(folded)
            #expect(names.contains(folded(pane.title)), "\(pane.title): scanner names \([scanned.displayName] + scanned.alternateNames)")
        }
    }
}
