import Foundation
import Testing
@testable import SettingsPanesKit

@Suite struct ScannerTests {
    func scan(_ reader: FakeReader, directories: [String] = ["/ext"], prefixes: [String] = ["/System/"]) -> SettingsScanResult {
        SettingsExtensionScanner(reader: reader, directories: directories, extensionListTargetPrefixes: prefixes).scan()
    }

    @Test func readsEveryField() throws {
        var reader = FakeReader()
        reader.addExtension(
            name: "Privacy.appex", identifier: "com.example.privacy",
            attributes: [
                "allowsXAppleSystemPreferencesURLScheme": true,
                "legacyBundleIdentifier": "com.example.old",
                "legacyPrefPaneBundleName": ["A.prefPane", "B.prefPane"],
                "url_alias": ["com.example.alias"],
                "alt_name": "Privacy & More",
                "hosted_bundles": ["com.example.hosted"],
                "scenes": ["icloud": ["label": "X"], "other": [:] as [String: Any]],
                "searchTermsFileName": "Terms",
                "representations": [
                    ["sidebar-name": "Login Password", "predicate": "x"],
                    ["sidebar-name": "BATTERY_PREF_TITLE"],
                    ["hidden": true],
                    "garbage",
                ] as [Any],
            ],
            info: [
                "CFBundleDisplayName": "InternalName",
                "CFBundleIcons": ["ISGraphicIconConfiguration": ["ISTypeIdentifier": "com.apple.graphic-icon.privacy"]],
            ],
            loctableName: "Privacy & Security",
            searchTerms: ("Terms", [
                "Privacy_B": ["localizableStrings": [["title": "Bee", "index": "b"], ["index": "no title"]]],
                "Privacy_A": ["localizableStrings": [["title": "Ay"]]],
                "Odd": "not a dictionary",
            ] as [String: Any]))
        let result = scan(reader)
        #expect(result.issues.isEmpty)
        let found = try #require(result.extensions.first)
        #expect(result.extensions.count == 1)
        #expect(found.identifier == "com.example.privacy")
        #expect(found.bundlePath == "/ext/Privacy.appex")
        #expect(found.displayName == "Privacy & Security")
        #expect(found.displayNameIsLocalized)
        #expect(found.allowsURLScheme)
        #expect(found.legacyIdentifiers == ["com.example.old"])
        #expect(found.legacyPrefPaneNames == ["A.prefPane", "B.prefPane"])
        #expect(found.urlAliases == ["com.example.alias"])
        #expect(found.alternateNames == ["Privacy & More", "Login Password"])
        #expect(found.hostedIdentifiers == ["com.example.hosted"])
        #expect(found.scenes == ["icloud", "other"])
        #expect(found.graphicIconType == "com.apple.graphic-icon.privacy")
        #expect(found.anchors.map(\.key) == ["Odd", "Privacy_A", "Privacy_B"])
        #expect(found.anchors.map(\.titles) == [[], ["Ay"], ["Bee"]])
    }

    @Test func nameFallsBackToStringsThenInfoPlist() {
        var reader = FakeReader()
        reader.addExtension(name: "A.appex", identifier: "a", info: ["CFBundleDisplayName": "RawA", "CFBundleName": "NameA"])
        reader.addExtension(name: "B.appex", identifier: "b", info: ["CFBundleName": "NameB"])
        reader.addExtension(name: "C.appex", identifier: "c", info: ["CFBundleDisplayName": ""])
        reader.addExtension(name: "D.appex", identifier: "d", info: ["CFBundleDisplayName": "RawD"])
        reader.files["/ext/D.appex/Contents/Resources/en.lproj/InfoPlist.strings"] =
            FakeReader.plist(["CFBundleDisplayName": "From Strings"])
        reader.addExtension(name: "E.appex", identifier: "e", info: ["CFBundleDisplayName": "RawE"])
        reader.files["/ext/E.appex/Contents/Resources/InfoPlist.loctable"] = Data("garbage".utf8)
        let byID = Dictionary(uniqueKeysWithValues: scan(reader).extensions.map { ($0.identifier, $0) })
        #expect(byID["a"]?.displayName == "RawA")
        #expect(byID["a"]?.displayNameIsLocalized == false)
        #expect(byID["b"]?.displayName == "NameB")
        #expect(byID["c"]?.displayName == "")
        #expect(byID["d"]?.displayName == "From Strings")
        #expect(byID["d"]?.displayNameIsLocalized == true)
        #expect(byID["e"]?.displayName == "RawE")
    }

    @Test func skipsOtherExtensionsSilentlyAndReportsBrokenOnes() {
        var reader = FakeReader()
        reader.addExtension(name: "Widget.appex", identifier: "com.example.widget", point: "com.apple.widgetkit-extension")
        reader.addExtension(name: "NoID.appex", identifier: nil)
        reader.addExtension(name: "EmptyID.appex", identifier: "")
        reader.addExtension(name: "Good.appex", identifier: "com.example.good")
        reader.addExtension(name: "Dup.appex", identifier: "com.example.good")
        // Garbage, empty and missing Info.plist; attributes of the wrong type.
        reader.directories["/ext"]! += ["Garbage.appex", "Empty.appex", "Missing.appex", "Array.appex", "WrongTypes.appex", "README.txt", ".DS_Store"]
        reader.files["/ext/Garbage.appex/Contents/Info.plist"] = Data([0xFF, 0x00, 0x13, 0x37])
        reader.files["/ext/Empty.appex/Contents/Info.plist"] = Data()
        reader.files["/ext/Array.appex/Contents/Info.plist"] = FakeReader.plist(["an", "array"])
        reader.files["/ext/WrongTypes.appex/Contents/Info.plist"] = FakeReader.plist([
            "CFBundleIdentifier": "com.example.wrong",
            "CFBundleDisplayName": 42,
            "CFBundleIcons": "nope",
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": SettingsExtensionScanner.settingsExtensionPoint,
                "SettingsExtensionAttributes": [
                    "allowsXAppleSystemPreferencesURLScheme": "yes",
                    "legacyBundleIdentifier": 7,
                    "legacyPrefPaneBundleName": [1, "Ok.prefPane", ""],
                    "hosted_bundles": "single",
                    "scenes": ["a", "b"],
                    "representations": "nope",
                    "searchTermsFileName": "../../../etc/passwd",
                ] as [String: Any],
            ] as [String: Any],
        ] as [String: Any])
        let result = scan(reader)
        #expect(result.extensions.map(\.identifier) == ["com.example.good", "com.example.wrong"])
        let wrong = result.extensions[1]
        #expect(wrong.allowsURLScheme == false)
        #expect(wrong.displayName == "")
        #expect(wrong.legacyIdentifiers.isEmpty)
        #expect(wrong.legacyPrefPaneNames == ["Ok.prefPane"])
        #expect(wrong.hostedIdentifiers == ["single"])
        #expect(wrong.scenes.isEmpty)
        #expect(wrong.anchors.isEmpty)
        #expect(wrong.graphicIconType == nil)
        let issues = Dictionary(grouping: result.issues, by: \.reason).mapValues { $0.map(\.path).sorted() }
        #expect(issues[.unreadableInfoPlist] == [
            "/ext/Array.appex", "/ext/Empty.appex", "/ext/Garbage.appex", "/ext/Missing.appex",
        ])
        #expect(issues[.missingIdentifier] == ["/ext/EmptyID.appex", "/ext/NoID.appex"])
        #expect(issues[.duplicateIdentifier] == ["/ext/Good.appex"])  // Dup sorts first and wins
        #expect(result.issues.count == 7)
    }

    @Test func followsExtensionListsOnlyToAllowedTargets() {
        var reader = FakeReader()
        reader.addExtension(directory: "/System/Cryptexes/App", name: "Passwords.appex", identifier: "com.example.passwords")
        reader.addExtension(directory: "/elsewhere", name: "Evil.appex", identifier: "com.example.evil")
        reader.directories["/ext"] = ["Passwords.appexlist", "Nowhere.appexlist", "Bad.appexlist", "Escape.appexlist", "Shape.appexlist"]
        reader.files["/ext/Passwords.appexlist"] = FakeReader.plist(
            ["AppExtensions": ["/System/Cryptexes/App/Passwords.appex": [:] as [String: Any]]])
        reader.files["/ext/Nowhere.appexlist"] = FakeReader.plist(
            ["AppExtensions": ["/System/Gone/Gone.appex": [:] as [String: Any]]])
        reader.files["/ext/Bad.appexlist"] = Data("not a plist".utf8)
        reader.files["/ext/Escape.appexlist"] = FakeReader.plist(["AppExtensions": [
            "/elsewhere/Evil.appex": [:] as [String: Any],
            "/System/../elsewhere/Evil.appex": [:] as [String: Any],
            "/System/Library/NotAnAppex": [:] as [String: Any],
        ]])
        reader.files["/ext/Shape.appexlist"] = FakeReader.plist(["AppExtensions": ["a", "b"]])
        let result = scan(reader)
        #expect(result.extensions.map(\.identifier) == ["com.example.passwords"])
        let reasons = Dictionary(grouping: result.issues, by: \.reason).mapValues(\.count)
        #expect(reasons[.malformedExtensionList] == 2)
        #expect(reasons[.extensionListTargetNotAllowed] == 3)
        #expect(reasons[.unreadableInfoPlist] == 1)  // the target that is not there
    }

    @Test func emptyAndUnreadableDirectories() {
        var reader = FakeReader()
        reader.directories["/empty"] = []
        let result = scan(reader, directories: ["/empty", "/missing"])
        #expect(result.extensions.isEmpty)
        #expect(result.issues == [SettingsScanIssue(path: "/missing", reason: .unreadableDirectory)])
        #expect(scan(reader, directories: []).extensions.isEmpty)
    }

    @Test func laterDirectoriesDoNotOverrideEarlierOnes() {
        var reader = FakeReader()
        reader.addExtension(directory: "/one", name: "A.appex", identifier: "same", loctableName: "First")
        reader.addExtension(directory: "/two/", name: "A.appex", identifier: "same", loctableName: "Second")
        let result = scan(reader, directories: ["/one", "/two/"])
        #expect(result.extensions.map(\.displayName) == ["First"])
        #expect(result.issues.map(\.reason) == [.duplicateIdentifier])
    }

    /// The real reader, on a temporary directory only.
    @Test func localReaderOnATemporaryDirectory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("SettingsPanesKitTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let contents = root.appendingPathComponent("Real.appex/Contents")
        try fm.createDirectory(at: contents.appendingPathComponent("Resources/en.lproj"), withIntermediateDirectories: true)
        try FakeReader.plist([
            "CFBundleIdentifier": "com.example.real",
            "CFBundleDisplayName": "Real",
            "EXAppExtensionAttributes": [
                "EXExtensionPointIdentifier": SettingsExtensionScanner.settingsExtensionPoint,
                "SettingsExtensionAttributes": ["allowsXAppleSystemPreferencesURLScheme": true, "searchTermsFileName": "T"],
            ] as [String: Any],
        ] as [String: Any]).write(to: contents.appendingPathComponent("Info.plist"))
        // XML plists work as well as binary ones.
        let xml = try PropertyListSerialization.data(
            fromPropertyList: ["Section": ["localizableStrings": [["title": "A Section"]]]], format: .xml, options: 0)
        try xml.write(to: contents.appendingPathComponent("Resources/en.lproj/T.searchTerms"))
        try fm.createDirectory(at: root.appendingPathComponent("Broken.appex"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("note.txt"))
        // An extension list pointing inside the temporary root is followed when the prefix allows it.
        let other = fm.temporaryDirectory.appendingPathComponent("SettingsPanesKitTests-other-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: other) }
        try fm.createDirectory(at: other.appendingPathComponent("Listed.appex/Contents"), withIntermediateDirectories: true)
        try FakeReader.plist([
            "CFBundleIdentifier": "com.example.listed",
            "EXAppExtensionAttributes": ["EXExtensionPointIdentifier": SettingsExtensionScanner.settingsExtensionPoint],
        ] as [String: Any]).write(to: other.appendingPathComponent("Listed.appex/Contents/Info.plist"))
        try FakeReader.plist(["AppExtensions": [other.path + "/Listed.appex": [:] as [String: Any]]])
            .write(to: root.appendingPathComponent("Listed.appexlist"))

        let scanner = SettingsExtensionScanner(
            reader: LocalSettingsFileReader(), directories: [root.path], extensionListTargetPrefixes: [other.path + "/"])
        let result = scanner.scan()
        #expect(result.extensions.map(\.identifier) == ["com.example.listed", "com.example.real"])
        #expect(result.extensions[1].anchors == [.init(key: "Section", titles: ["A Section"])])
        #expect(result.extensions[0].allowsURLScheme == false)
        #expect(result.issues == [SettingsScanIssue(path: root.path + "/Broken.appex", reason: .unreadableInfoPlist)])

        let reader = LocalSettingsFileReader()
        #expect(reader.data(atPath: root.path + "/absent") == nil)
        #expect(throws: (any Error).self) { try reader.entryNames(inDirectory: root.path + "/absent") }
    }
}

@Suite struct RefreshTests {
    let catalog = SettingsPaneCatalog.bundled
    let privacy = "com.apple.settings.PrivacySecurity.extension"

    /// A scan that agrees with the bundled table for every pane.
    func agreeingScan() -> [ScannedSettingsExtension] {
        catalog.panes.map { pane in
            ScannedSettingsExtension(
                identifier: pane.paneIdentifier, displayName: "Scanned " + pane.title,
                scenes: pane.paneIdentifier == "com.apple.systempreferences.AppleIDSettings" ? ["icloud"] : [])
        }
    }

    @Test func emptyScanChangesNothing() {
        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: []))
        #expect(refresh.catalog.destinations == catalog.destinations)
        #expect(refresh.removed.isEmpty && refresh.added.isEmpty)
    }

    @Test func agreeingScanKeepsEverythingAndCuratedTitles() {
        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: agreeingScan()))
        #expect(refresh.removed.isEmpty && refresh.added.isEmpty)
        #expect(refresh.catalog.destinations == catalog.destinations)
        #expect(refresh.catalog.destination(id: "com.apple.BluetoothSettings")?.title == "Bluetooth")
    }

    @Test func missingPanesAndAnchorsAreDropped() {
        var scan = agreeingScan()
        scan.removeAll { $0.identifier == "com.apple.BluetoothSettings" }
        // Privacy pane present with search terms that lack Full Disk Access.
        scan.removeAll { $0.identifier == privacy }
        scan.append(ScannedSettingsExtension(
            identifier: privacy, displayName: "Privacy & Security",
            anchors: [.init(key: "Privacy_Camera"), .init(key: "Privacy_Accessibility")]))
        // Apple Account without the icloud scene; Sharing no longer allows the scheme.
        scan.removeAll { $0.identifier == "com.apple.systempreferences.AppleIDSettings" }
        scan.append(ScannedSettingsExtension(identifier: "com.apple.systempreferences.AppleIDSettings", displayName: "Apple Account"))
        scan.removeAll { $0.identifier == "com.apple.Sharing-Settings.extension" }
        scan.append(ScannedSettingsExtension(identifier: "com.apple.Sharing-Settings.extension", displayName: "Sharing", allowsURLScheme: false))

        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: scan))
        let after = refresh.catalog
        #expect(after.destination(id: "com.apple.BluetoothSettings") == nil)
        #expect(refresh.removed.contains("com.apple.BluetoothSettings"))
        #expect(after.destination(id: privacy) != nil)
        #expect(after.destination(id: "\(privacy)?Privacy_Camera") != nil)
        #expect(after.destination(id: "\(privacy)?Privacy_AllFiles") == nil)
        #expect(refresh.removed.contains("\(privacy)?Privacy_AllFiles"))
        #expect(after.destination(id: "com.apple.systempreferences.AppleIDSettings") != nil)
        #expect(after.destination(id: "com.apple.systempreferences.AppleIDSettings:icloud") == nil)
        #expect(after.destination(id: "com.apple.Sharing-Settings.extension") == nil)
        #expect(after.destination(id: "com.apple.Sharing-Settings.extension?Services_RemoteLogin") == nil)
        #expect(refresh.added.isEmpty)
        #expect(Set(refresh.removed).count == refresh.removed.count)
        #expect(refresh.removed.count == catalog.destinations.count - after.destinations.count)
        // Search reflects the refresh.
        #expect(after.search("bluetooth").first?.destination.id != "com.apple.BluetoothSettings")
        #expect(after.search("full disk access").isEmpty)
        // Keyboard had no search terms in this scan: its anchors stay.
        #expect(after.destination(id: "com.apple.Keyboard-Settings.extension?Shortcuts") != nil)
    }

    @Test func newPanesAreAddedButHiddenOnesAreNot() throws {
        var scan = agreeingScan()
        scan.removeAll { $0.identifier == "com.apple.systempreferences.GeneralSettings" }
        scan.append(ScannedSettingsExtension(
            identifier: "com.apple.systempreferences.GeneralSettings", displayName: "General",
            hostedIdentifiers: ["com.apple.Future-Settings.extension"]))
        scan.append(ScannedSettingsExtension(
            identifier: "com.apple.Future-Settings.extension", displayName: "FutureInternal",
            displayNameIsLocalized: false, legacyIdentifiers: ["com.apple.preference.future"],
            alternateNames: ["Future Things"], graphicIconType: "com.apple.graphic-icon.future"))
        scan.append(ScannedSettingsExtension(identifier: "com.apple.Top-Settings.extension", displayName: "Top Level"))
        scan.append(ScannedSettingsExtension(identifier: "com.apple.NoScheme", displayName: "No Scheme", allowsURLScheme: false))
        scan.append(ScannedSettingsExtension(identifier: "com.apple.Nameless", displayName: ""))
        scan.append(ScannedSettingsExtension(identifier: "bad identifier!", displayName: "Bad"))
        for hidden in SettingsPaneCatalog.hiddenPaneIdentifiers {
            scan.append(ScannedSettingsExtension(identifier: hidden, displayName: "Hidden"))
        }
        let refresh = catalog.refreshed(with: SettingsScanResult(extensions: scan))
        #expect(refresh.removed.isEmpty)
        #expect(Set(refresh.added) == ["com.apple.Future-Settings.extension", "com.apple.Top-Settings.extension"])
        let future = try #require(refresh.catalog.destination(id: "com.apple.Future-Settings.extension"))
        #expect(future.title == "Future Things")
        #expect(future.subtitle == "System Settings › General")
        #expect(future.keywords == ["FutureInternal"])
        #expect(future.provenance == .scannedExtension)
        #expect(future.graphicIconType == "com.apple.graphic-icon.future")
        #expect(future.url.absoluteString == "x-apple.systempreferences:com.apple.Future-Settings.extension")
        #expect(future.legacyURL?.absoluteString == "x-apple.systempreferences:com.apple.preference.future")
        #expect(refresh.catalog.destination(id: "com.apple.Top-Settings.extension")?.subtitle == "System Settings")
        #expect(refresh.catalog.search("future things").first?.destination.id == future.id)
        // Refreshing again with the same scan is stable.
        let again = refresh.catalog.refreshed(with: SettingsScanResult(extensions: scan))
        #expect(again.added.isEmpty && again.removed.isEmpty)
        #expect(again.catalog.destinations == refresh.catalog.destinations)
    }

    @Test func aStubScannerPlugsIn() {
        struct Stub: SettingsPaneScanning {
            func scan() -> SettingsScanResult {
                SettingsScanResult(extensions: [ScannedSettingsExtension(identifier: "com.apple.BluetoothSettings", displayName: "Bluetooth")])
            }
        }
        let scanner: any SettingsPaneScanning = Stub()
        let refresh = SettingsPaneCatalog.bundled.refreshed(with: scanner.scan())
        // One pane out of fifty is not evidence that the rest are gone.
        #expect(refresh.removed.isEmpty && refresh.added.isEmpty)
        #expect(refresh.catalog.destinations == SettingsPaneCatalog.bundled.destinations)
        #expect(refresh.unconfirmed.count == SettingsPaneCatalog.bundled.destinations.count - 1)
        #expect(!refresh.unconfirmed.contains("com.apple.BluetoothSettings"))
    }
}
