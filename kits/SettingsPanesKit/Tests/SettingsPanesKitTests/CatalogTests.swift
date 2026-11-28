import Foundation
import Testing
@testable import SettingsPanesKit

@Suite struct CatalogTests {
    let catalog = SettingsPaneCatalog.bundled

    @Test func bundledTableIsPopulated() {
        #expect(catalog.panes.count >= 45)
        #expect(catalog.destinations.count > catalog.panes.count + 50)
    }

    @Test func idsAreUniqueAndLookUp() {
        let ids = catalog.destinations.map(\.id)
        #expect(Set(ids).count == ids.count)
        for destination in catalog.destinations {
            #expect(catalog.destination(id: destination.id) == destination)
        }
        #expect(catalog.destination(id: "nope") == nil)
        // The raw table has no duplicates either (the catalogue would hide them).
        #expect(BundledTable.destinations().count == catalog.destinations.count)
    }

    @Test func everyURLUsesTheSchemeAndCarriesTheIdentifier() {
        for destination in catalog.destinations {
            #expect(destination.url.scheme == "x-apple.systempreferences")
            let text = destination.url.absoluteString
            #expect(text.hasPrefix("x-apple.systempreferences:" + destination.paneIdentifier))
            #expect(!text.contains(" "))
            #expect(!destination.title.isEmpty)
            #expect(destination.subtitle.hasPrefix("System Settings"))
            #expect(!destination.symbolName.isEmpty)
            if let legacy = destination.legacyURL {
                #expect(legacy.scheme == "x-apple.systempreferences")
                #expect(legacy != destination.url)
            }
            switch destination.kind {
            case .pane:
                #expect(destination.anchor == nil)
                #expect(text == "x-apple.systempreferences:" + destination.paneIdentifier)
                #expect(destination.provenance == .extensionIdentifier)
            case .section:
                #expect(destination.anchor != nil)
                #expect(destination.provenance == .searchTermsAnchor || destination.provenance == .sidebarScene)
            }
        }
    }

    @Test func wellKnownDeepLinks() {
        let privacy = "com.apple.settings.PrivacySecurity.extension"
        let expected: [(String, String)] = [
            ("com.apple.BluetoothSettings", "x-apple.systempreferences:com.apple.BluetoothSettings"),
            ("\(privacy)?Privacy_AllFiles", "x-apple.systempreferences:\(privacy)?Privacy_AllFiles"),
            ("\(privacy)?Privacy_FilesAndFolders", "x-apple.systempreferences:\(privacy)?Privacy_FilesAndFolders"),
            ("\(privacy)?Privacy_Accessibility", "x-apple.systempreferences:\(privacy)?Privacy_Accessibility"),
            ("\(privacy)?Privacy_ListenEvent", "x-apple.systempreferences:\(privacy)?Privacy_ListenEvent"),
            ("\(privacy)?Privacy_Automation", "x-apple.systempreferences:\(privacy)?Privacy_Automation"),
            ("com.apple.Screen-Time-Settings.extension?path=downtime",
             "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension?path=downtime"),
            ("com.apple.systempreferences.AppleIDSettings:icloud",
             "x-apple.systempreferences:com.apple.systempreferences.AppleIDSettings:icloud"),
        ]
        for (id, url) in expected {
            #expect(catalog.destination(id: id)?.url.absoluteString == url, "\(id)")
        }
        let fda = catalog.destination(id: "\(privacy)?Privacy_AllFiles")
        #expect(fda?.title == "Full Disk Access")
        #expect(fda?.subtitle == "System Settings › Privacy & Security")
        #expect(fda?.legacyURL?.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        let login = catalog.destination(id: "com.apple.LoginItems-Settings.extension")
        #expect(login?.subtitle == "System Settings › General")
        let openAtLogin = catalog.destination(id: "com.apple.LoginItems-Settings.extension?startupItemsPref")
        #expect(openAtLogin?.subtitle == "System Settings › General › Login Items & Extensions")
    }

    @Test func everySectionHasItsPane() {
        let paneIDs = Set(catalog.panes.map(\.paneIdentifier))
        for destination in catalog.destinations where destination.kind == .section {
            #expect(paneIDs.contains(destination.paneIdentifier), "\(destination.id)")
        }
    }

    @Test func hiddenPanesAreNotInTheTable() {
        for hidden in SettingsPaneCatalog.hiddenPaneIdentifiers {
            #expect(catalog.destination(id: hidden) == nil)
        }
    }

    @Test func destinationInitRejectsWhatCannotFormAURL() {
        #expect(SettingsDestination(paneIdentifier: "", title: "X", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(paneIdentifier: "com.x y", title: "X", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(paneIdentifier: "com.x/../y", title: "X", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(paneIdentifier: "com.x?evil", title: "X", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(paneIdentifier: "com.x", title: "", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(paneIdentifier: "com.x", anchor: "", title: "X", provenance: .scannedExtension) == nil)
        #expect(SettingsDestination(
            paneIdentifier: "com.x", anchor: "a b", anchorIsScene: true, title: "X", provenance: .sidebarScene) == nil)
        // An anchor with spaces and odd characters is percent-encoded, not rejected.
        let odd = SettingsDestination(
            paneIdentifier: "com.x", anchor: "VPN on Demand#é", title: "X", provenance: .searchTermsAnchor)
        #expect(odd?.url.absoluteString == "x-apple.systempreferences:com.x?VPN%20on%20Demand%23%C3%A9")
        #expect(odd?.id == "com.x?VPN on Demand#é")
        #expect(odd?.kind == .section)
        // A bad legacy identifier only drops the legacy URL.
        let noLegacy = SettingsDestination(
            paneIdentifier: "com.x", title: "X", legacyPaneIdentifier: "bad id", provenance: .scannedExtension)
        #expect(noLegacy != nil)
        #expect(noLegacy?.legacyURL == nil)
    }

    @Test func duplicateIDsKeepTheFirst() throws {
        let a = try #require(SettingsDestination(paneIdentifier: "com.x", title: "First", provenance: .scannedExtension))
        let b = try #require(SettingsDestination(paneIdentifier: "com.x", title: "Second", provenance: .scannedExtension))
        let small = SettingsPaneCatalog(destinations: [a, b])
        #expect(small.destinations.count == 1)
        #expect(small.destination(id: "com.x")?.title == "First")
        #expect(titles(small.search("second")).isEmpty)
    }

    @Test func emptyCatalogue() {
        let empty = SettingsPaneCatalog(destinations: [])
        #expect(empty.search("bluetooth").isEmpty)
        #expect(empty.panes.isEmpty)
    }
}
