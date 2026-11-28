import Foundation
import Testing
@testable import SettingsPanesKit

// Tests added while fixing the review findings: the general rules behind the
// reviewer's hand-picked cases, and the new refresh and scanner behaviour.

private func key(_ text: String) -> String { String(decoding: TextFolding.key(text), as: UTF8.self) }
private func compact(_ text: String) -> String { key(text).replacingOccurrences(of: " ", with: "") }

@Suite struct NoiseWordTests {
    let catalog = SettingsPaneCatalog.bundled
    func top(_ query: String) -> SettingsDestination? { catalog.search(query, limit: 1).first?.destination }

    @Test func andIsDroppedFromKeysAndQueries() {
        #expect(key("Privacy & Security") == "privacy security")
        #expect(key("privacy and security") == "privacy security")
        #expect(key("Files and Folders") == "files folders")
        #expect(key("and") == "and")          // nothing else left: kept
        #expect(key("And AND and") == "and and and")
        #expect(key("Android and Sand") == "android sand")
        #expect(key("and then") == "then")
        #expect(key("") == "")
        // A query that is only "and" still behaves like any other word.
        #expect(catalog.search("and").allSatisfy { compact($0.destination.title + $0.destination.keywords.joined()).contains("and") || $0.score < 500 })
    }

    /// Every "X & Y" title is found when typed with "and", at every keystroke
    /// from the "a" of "and" onward.
    @Test func everyAmpersandTitleCanBeTypedWithAnd() {
        for destination in catalog.destinations where destination.title.contains("&") {
            let spoken = destination.title.replacingOccurrences(of: "&", with: "and")
            let from = spoken.range(of: " and")!.upperBound
            var index = spoken.index(from, offsetBy: -3)
            while index <= spoken.endIndex {
                let query = String(spoken[..<index])
                let hits = catalog.search(query, limit: 3)
                if destination.kind == .pane {
                    #expect(hits.first?.destination.id == destination.id, "\(query.debugDescription) → \(titles(hits))")
                } else if index == spoken.endIndex {
                    // Sections share first words with panes, and a pane may carry the
                    // same name as a keyword (AirDrop & Handoff): top two for the whole name.
                    #expect(hits.prefix(2).contains { $0.destination.id == destination.id }, "\(query.debugDescription) → \(titles(hits))")
                }
                if index == spoken.endIndex { break }
                index = spoken.index(after: index)
            }
        }
    }

    /// "bluetooth settings" keeps Bluetooth in the list at every keystroke of
    /// the extra word, and on top once no real match is left.
    @Test(arguments: ["settings", "preferences", "prefs", "pane"])
    func aTrailingOrdinaryWordIsOptional(word: String) {
        for (name, id) in [("bluetooth", "com.apple.BluetoothSettings"), ("wi-fi", "com.apple.wifi-settings-extension"),
                           ("displays", "com.apple.Displays-Settings.extension")] {
            for length in 1...word.count {
                let query = name + " " + word.prefix(length)
                let hits = catalog.search(query, limit: 8)
                #expect(hits.contains { $0.destination.id == id }, "\(query) → \(titles(hits))")
            }
            #expect(top(name + " " + word)?.id == id)
        }
    }

    @Test func aTypedLetterThatMatchesBeatsDroppingIt() {
        // "bluetooth s" could be "bluetooth settings" or Bluetooth Sharing: the real match wins.
        let hits = catalog.search("bluetooth s", limit: 3)
        #expect(hits.first?.destination.anchor == "Services_BluetoothSharing")
        #expect(hits.dropFirst().first?.destination.id == "com.apple.BluetoothSettings")
        #expect(top("privacy s")?.id == "com.apple.settings.PrivacySecurity.extension")
        #expect(top("privacy cam")?.anchor == "Privacy_Camera")
        // "displays s" is Sidecar; "displays settings" is the pane, not Advanced Display Settings.
        #expect(top("displays s")?.title == "Sidecar")
        #expect(top("displays settings")?.id == "com.apple.Displays-Settings.extension")
        // The keywords that contain the optional words still match exactly.
        #expect(top("system settings")?.id == "com.apple.systempreferences.GeneralSettings")
        #expect(top("system preferences")?.id == "com.apple.systempreferences.GeneralSettings")
        #expect(top("settings")?.id == "com.apple.systempreferences.GeneralSettings")
        #expect(top("advanced display settings")?.title == "Advanced Display Settings")
        // An optional word alone, or first, is an ordinary word.
        #expect(catalog.search("pane zzzz").isEmpty)
        #expect(catalog.search("zzzz settings").isEmpty)
    }
}

@Suite struct RankingRuleTests {
    let catalog = SettingsPaneCatalog.bundled

    /// The rule behind the reviewer's ten cases, swept over every prefix of
    /// every title: when some title starts with what was typed, the top row
    /// is such a title, or a pane with a keyword that is exactly the query.
    @Test func whenATitleStartsWithTheQueryTheTopRowIsOneOrAPaneNamedExactlyThat() {
        var violations: [String] = []
        var seen: Set<String> = []
        for destination in catalog.destinations {
            let title = Array(key(destination.title))
            for length in 1...title.count {
                let query = String(title.prefix(length)).trimmingCharacters(in: .whitespaces)
                guard seen.insert(query).inserted else { continue }
                guard let top = catalog.search(query, limit: 1).first?.destination else {
                    violations.append("\(query): nothing")
                    continue
                }
                let wanted = compact(query)
                let titleStarts = compact(top.title).hasPrefix(wanted)
                let paneNamedExactly = top.kind == .pane && top.keywords.contains { compact($0) == wanted }
                if !titleStarts && !paneNamedExactly { violations.append("\(query) → \(top.title)") }
            }
        }
        #expect(violations.isEmpty, "\(violations)")
    }

    /// A pane title prefix outranks every section; among sections a title
    /// prefix outranks any keyword prefix.
    @Test func bandsAreOrdered() {
        func score(_ query: String, _ id: String) -> Int {
            catalog.search(query, limit: 1000).first { $0.destination.id == id }?.score ?? 0
        }
        let privacy = "com.apple.settings.PrivacySecurity.extension"
        #expect(score("bluetooth", "com.apple.BluetoothSettings") == 2000)           // pane title, exact
        #expect((1830...1900).contains(score("blue", "com.apple.BluetoothSettings"))) // pane title, prefix
        #expect(score("audio", "com.apple.Sound-Settings.extension") == 1700)        // pane keyword, exact
        #expect(score("automation", "\(privacy)?Privacy_Automation") == 1600)        // section title, exact
        #expect((1430...1500).contains(score("autom", "\(privacy)?Privacy_Automation")))
        #expect(score("fda", "\(privacy)?Privacy_AllFiles") <= 1300)
        #expect((1180...1250).contains(score("autom", "com.apple.Users-Groups-Settings.extension")))
        #expect(score("files", "\(privacy)?Privacy_FilesAndFolders")
            > score("files", "com.apple.Sharing-Settings.extension?Services_FileSharing"))
        // Shorter name first within a band: "class" stays on Classroom.
        #expect(catalog.search("class").first?.destination.title == "Classroom")
        #expect(catalog.search("class p").first?.destination.title == "Class Progress")
    }

    @Test func subsequenceIsTheLastTier() {
        #expect(catalog.search("bltth").first?.destination.id == "com.apple.BluetoothSettings")
        #expect(catalog.search("kybrd").first?.destination.id == "com.apple.Keyboard-Settings.extension")
        #expect(catalog.search("sysprefs").first?.destination.id == "com.apple.systempreferences.GeneralSettings")
        #expect(catalog.search("prefs").first?.destination.id == "com.apple.systempreferences.GeneralSettings")
        // Below every anchored match.
        let hits = catalog.search("dsp", limit: 50)
        #expect(zip(hits, hits.dropFirst()).allSatisfy { $0.score >= $1.score })
        #expect(catalog.search("bltth").allSatisfy { $0.score < 540 })
        // Must start at a word start, stay compact, and be three letters or more.
        #expect(catalog.search("ltth").isEmpty)
        #expect(catalog.search("bq").isEmpty)
        #expect(catalog.search("zzzzqqq").isEmpty)
        // Reordered words are not matched (see README).
        #expect(catalog.search("tooth blue").isEmpty)
    }

    @Test func headphonesIsOfferedWithItsNote() throws {
        let pane = try #require(catalog.search("headphones").first?.destination)
        #expect(pane.id == "com.apple.HeadphoneSettings")
        #expect(pane.availabilityNote != nil)
        #expect(pane.url.absoluteString == "x-apple.systempreferences:com.apple.HeadphoneSettings")
        // Bluetooth, always present, stays first for "airpods".
        #expect(catalog.search("airpods").map(\.destination.title).prefix(2) == ["Bluetooth", "Headphones"])
    }

    @Test func onlyTheStartOfAHugeQueryIsRead() {
        let padding = String(repeating: " ", count: 400)
        #expect(catalog.search(padding + "bluetooth").first?.destination.id == "com.apple.BluetoothSettings")
        #expect(catalog.search(String(repeating: " ", count: 600) + "bluetooth").isEmpty)
        #expect(catalog.search(String(repeating: "–", count: 600) + "bluetooth").isEmpty)  // non-ASCII path
        #expect(catalog.search(String(repeating: " ", count: 300) + "blüetooth").count > 0)
        #expect(catalog.search(String(repeating: " ", count: 600) + "blüetooth").isEmpty)
        #expect(catalog.search(String(repeating: "é", count: 2_000_000)).isEmpty)
    }
}

@Suite struct RefreshEvidenceTests {
    let catalog = SettingsPaneCatalog.bundled

    func fullScan(except missing: Set<String> = []) -> [ScannedSettingsExtension] {
        catalog.panes.filter { !missing.contains($0.paneIdentifier) }.map {
            ScannedSettingsExtension(identifier: $0.paneIdentifier, displayName: $0.title, scenes: ["icloud"])
        }
    }

    @Test func completenessFollowsTheIssues() {
        func scan(_ reason: SettingsScanIssue.Reason) -> SettingsScanResult {
            SettingsScanResult(extensions: [], issues: [SettingsScanIssue(path: "/x", reason: reason)])
        }
        #expect(SettingsScanResult(extensions: []).isComplete)
        #expect(!scan(.unreadableDirectory).isComplete)
        #expect(!scan(.unreadableInfoPlist).isComplete)
        #expect(!scan(.malformedExtensionList).isComplete)
        #expect(!scan(.extensionListTargetNotAllowed).isComplete)
        #expect(scan(.missingIdentifier).isComplete)
        #expect(scan(.duplicateIdentifier).isComplete)
    }

    @Test func aCompleteScanRemovesAnAbsentPaneAndAnIncompleteOneDoesNot() {
        let bluetooth = "com.apple.BluetoothSettings"
        let complete = catalog.refreshed(with: SettingsScanResult(extensions: fullScan(except: [bluetooth])))
        #expect(complete.removed == [bluetooth])
        #expect(complete.unconfirmed.isEmpty)
        for reason in [SettingsScanIssue.Reason.unreadableDirectory, .unreadableInfoPlist, .malformedExtensionList,
                       .extensionListTargetNotAllowed] {
            let incomplete = catalog.refreshed(with: SettingsScanResult(
                extensions: fullScan(except: [bluetooth]), issues: [SettingsScanIssue(path: "/x", reason: reason)]))
            #expect(incomplete.removed.isEmpty)
            #expect(incomplete.unconfirmed == [bluetooth])
            #expect(incomplete.catalog.destination(id: bluetooth) != nil)
        }
    }

    /// Positive evidence still removes during an incomplete scan.
    @Test func positiveEvidenceRemovesEvenWhenTheScanIsIncomplete() {
        let privacy = "com.apple.settings.PrivacySecurity.extension"
        var extensions = fullScan(except: [privacy, "com.apple.Sharing-Settings.extension"])
        extensions.append(ScannedSettingsExtension(
            identifier: privacy, displayName: "Privacy & Security", anchors: [.init(key: "Privacy_Camera")]))
        extensions.append(ScannedSettingsExtension(
            identifier: "com.apple.Sharing-Settings.extension", displayName: "Sharing", allowsURLScheme: false))
        let refresh = catalog.refreshed(with: SettingsScanResult(
            extensions: extensions, issues: [SettingsScanIssue(path: "/x", reason: .unreadableDirectory)]))
        #expect(refresh.removed.contains("\(privacy)?Privacy_AllFiles"))
        #expect(refresh.removed.contains("com.apple.Sharing-Settings.extension"))
        #expect(refresh.removed.contains("com.apple.Sharing-Settings.extension?Services_RemoteLogin"))
        #expect(refresh.catalog.destination(id: "\(privacy)?Privacy_Camera") != nil)
        #expect(refresh.catalog.destination(id: privacy) != nil)
    }

    /// A complete scan that finds under half of the listed panes is not believed.
    @Test func aScanThatFindsTooLittleRemovesNothing() {
        let panes = catalog.panes.map(\.paneIdentifier)
        let fewer = Set(panes.suffix(panes.count / 2 + 2))
        let thin = catalog.refreshed(with: SettingsScanResult(extensions: fullScan(except: fewer)))
        #expect(thin.removed.isEmpty)
        #expect(!thin.unconfirmed.isEmpty)
        #expect(thin.catalog.destinations == catalog.destinations)
        let most = Set(panes.suffix(panes.count / 2 - 2))
        let healthy = catalog.refreshed(with: SettingsScanResult(extensions: fullScan(except: most)))
        #expect(!healthy.removed.isEmpty)
        #expect(healthy.unconfirmed.isEmpty)
    }

    @Test func anUnlocalisedBundleNameIsNeverUsedAsATitle() {
        var extensions = fullScan()
        extensions.append(ScannedSettingsExtension(
            identifier: "com.example.internal", displayName: "NewThingSettingsExtension", displayNameIsLocalized: false))
        extensions.append(ScannedSettingsExtension(identifier: "com.example.empty", displayName: ""))
        extensions.append(ScannedSettingsExtension(
            identifier: "com.example.sidebar", displayName: "PowerPreferences", displayNameIsLocalized: false,
            alternateNames: ["Energy", "Battery"], sidebarIconTypes: ["com.apple.graphic-icon.energy", "com.apple.graphic-icon.battery"]))
        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: extensions))
        #expect(refresh.unnamed == ["com.example.internal", "com.example.empty"])
        #expect(refresh.added == ["com.example.sidebar"])
        let added = refresh.catalog.destination(id: "com.example.sidebar")
        #expect(added?.title == "Energy")
        #expect(added?.keywords == ["Battery", "PowerPreferences"])
        #expect(added?.graphicIconType == "com.apple.graphic-icon.energy")
        #expect(refresh.catalog.destination(id: "com.example.internal") == nil)
    }

    /// A catalogue filtered down to sections gets the curated pane row back,
    /// not a row built from the scan.
    @Test func aMissingPaneRowComesBackCurated() throws {
        let privacy = "com.apple.settings.PrivacySecurity.extension"
        let fullDisk = try #require(catalog.destination(id: "\(privacy)?Privacy_AllFiles"))
        let refresh = SettingsPaneCatalog(destinations: [fullDisk]).refreshed(with: SettingsScanResult(extensions: [
            ScannedSettingsExtension(identifier: privacy, displayName: "Scanned Name", anchors: [.init(key: "Privacy_AllFiles")])
        ]))
        #expect(refresh.added == [privacy])
        #expect(refresh.catalog.destination(id: privacy) == catalog.destination(id: privacy))
        #expect(refresh.catalog.destination(id: privacy)?.provenance == .extensionIdentifier)
        // An anchor the scan contradicts still goes, pane row or not.
        let gone = SettingsPaneCatalog(destinations: [fullDisk]).refreshed(with: SettingsScanResult(extensions: [
            ScannedSettingsExtension(identifier: privacy, displayName: "Privacy", anchors: [.init(key: "Privacy_Camera")])
        ]))
        #expect(gone.removed == [fullDisk.id])
    }
}

@Suite struct SidebarRepresentationTests {
    let battery: [String: Any] = [
        "allowsXAppleSystemPreferencesURLScheme": true,
        "representations": [
            ["sidebar-iconUTTypeIdentifier": "com.apple.graphic-icon.energy", "sidebar-name": "ENERGY_SAVER_PREF_TITLE",
             "predicate": "powersource.battery != YES"],
            ["sidebar-iconUTTypeIdentifier": "com.apple.graphic-icon.battery", "sidebar-name": "BATTERY_PREF_TITLE",
             "predicate": "powersource.battery == YES"],
            ["sidebar-name": "MISSING_KEY"],
            ["sidebar-name": "Plain Name", "sidebar-iconUTTypeIdentifier": "com.apple.graphic-icon.battery"],
            "not a dictionary", ["sidebar-name": 7, "sidebar-iconUTTypeIdentifier": ""],
        ] as [Any],
    ]

    func scanOne(_ reader: FakeReader) -> ScannedSettingsExtension? {
        SettingsExtensionScanner(reader: reader, directories: ["/ext"]).scan().extensions.first
    }

    @Test func sidebarNameKeysResolveThroughTheLoctable() {
        var reader = FakeReader()
        reader.addExtension(name: "Power.appex", identifier: "com.example.power", attributes: battery,
                            info: ["CFBundleDisplayName": "PowerPreferences"])
        reader.files["/ext/Power.appex/Contents/Resources/Localizable.loctable"] = FakeReader.plist([
            "en": ["ENERGY_SAVER_PREF_TITLE": "Energy", "BATTERY_PREF_TITLE": "Battery"],
            "fr": ["BATTERY_PREF_TITLE": "Batterie"],
        ])
        let found = scanOne(reader)
        #expect(found?.displayName == "PowerPreferences")
        #expect(found?.displayNameIsLocalized == false)
        #expect(found?.alternateNames == ["Energy", "Battery", "Plain Name"])
        #expect(found?.sidebarIconTypes == ["com.apple.graphic-icon.energy", "com.apple.graphic-icon.battery"])
        #expect(found?.graphicIconType == nil)  // two candidates: not chosen
    }

    @Test func stringsFileFallbackAndUnresolvedKeys() {
        var reader = FakeReader()
        reader.addExtension(name: "Power.appex", identifier: "com.example.power", attributes: battery)
        reader.files["/ext/Power.appex/Contents/Resources/en.lproj/Localizable.strings"] = FakeReader.plist(
            ["BATTERY_PREF_TITLE": "Battery", "ENERGY_SAVER_PREF_TITLE": ""])
        #expect(scanOne(reader)?.alternateNames == ["Battery", "Plain Name"])

        var bare = FakeReader()
        bare.addExtension(name: "Power.appex", identifier: "com.example.power", attributes: battery)
        bare.files["/ext/Power.appex/Contents/Resources/Localizable.loctable"] = Data("garbage".utf8)
        #expect(scanOne(bare)?.alternateNames == ["Plain Name"])
    }

    @Test func aSingleSidebarIconTypeBecomesTheIconType() {
        var reader = FakeReader()
        reader.addExtension(name: "One.appex", identifier: "com.example.one", attributes: [
            "representations": [["sidebar-iconUTTypeIdentifier": "com.apple.graphic-icon.one"]]
        ])
        #expect(scanOne(reader)?.graphicIconType == "com.apple.graphic-icon.one")
        // CFBundleIcons wins when both are present.
        var both = FakeReader()
        both.addExtension(
            name: "Two.appex", identifier: "com.example.two",
            attributes: ["representations": [["sidebar-iconUTTypeIdentifier": "com.apple.graphic-icon.sidebar"]]],
            info: ["CFBundleIcons": ["ISGraphicIconConfiguration": ["ISTypeIdentifier": "com.apple.graphic-icon.bundle"]]])
        #expect(scanOne(both)?.graphicIconType == "com.apple.graphic-icon.bundle")
        #expect(scanOne(both)?.sidebarIconTypes == ["com.apple.graphic-icon.sidebar"])
    }
}
