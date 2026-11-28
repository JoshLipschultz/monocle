import Foundation
import Testing
@testable import SettingsPanesKit

/// Read-only checks of the bundled table against the Mac running the tests.
/// Skipped unless this is macOS 27 with the system extension folder present.
/// Nothing is launched and no URL is opened.
private let isMacOS27WithExtensions: Bool = {
    var isDirectory: ObjCBool = false
    return ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 27
        && FileManager.default.fileExists(
            atPath: SettingsExtensionScanner.systemExtensionDirectory, isDirectory: &isDirectory)
        && isDirectory.boolValue
}()

private let symbolListPath = "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"

@Suite(.enabled(if: isMacOS27WithExtensions, "needs macOS 27 and /System/Library/ExtensionKit/Extensions"))
struct OnThisMacTests {
    static let scan = SettingsExtensionScanner().scan()
    var byID: [String: ScannedSettingsExtension] {
        Dictionary(uniqueKeysWithValues: Self.scan.extensions.map { ($0.identifier, $0) })
    }

    @Test func scanFindsThePanes() {
        #expect(Self.scan.extensions.count >= 45)
        #expect(Self.scan.issues.isEmpty, "\(Self.scan.issues)")
    }

    @Test func everyBundledPaneIdentifierExistsAndAllowsTheURLScheme() {
        let byID = byID
        for pane in SettingsPaneCatalog.bundled.panes {
            let scanned = byID[pane.paneIdentifier]
            #expect(scanned != nil, "\(pane.paneIdentifier) (\(pane.title)) is not installed")
            #expect(scanned?.allowsURLScheme == true, "\(pane.paneIdentifier) does not allow the URL scheme")
        }
    }

    @Test func everyBundledAnchorIsInThePanesSearchTerms() {
        let byID = byID
        for section in SettingsPaneCatalog.bundled.destinations where section.kind == .section {
            guard let scanned = byID[section.paneIdentifier], let anchor = section.anchor else { continue }
            switch section.provenance {
            case .sidebarScene:
                #expect(scanned.scenes.contains(anchor), "\(section.id): scene not declared")
            default:
                #expect(scanned.anchors.contains { $0.key == anchor }, "\(section.id): anchor not in searchTerms")
            }
        }
    }

    @Test func bundledLegacyIdentifiersAndIconTypesMatchTheInfoPlists() {
        let byID = byID
        for pane in BundledTable.panes {
            guard let scanned = byID[pane.id] else { continue }
            for legacy in pane.legacy {
                #expect(scanned.legacyIdentifiers.contains(legacy), "\(pane.id): legacy \(legacy)")
            }
            if let graphic = pane.graphic {
                // Battery lists two icon types by predicate: see `sidebarIconTypes`.
                let reported = scanned.graphicIconType.map { [$0] } ?? scanned.sidebarIconTypes
                #expect(reported.contains(graphic), "\(pane.id): \(reported)")
            }
        }
    }

    @Test func panesShownUnderGeneralMatchItsHostedList() {
        let hosted = Set(byID[SettingsPaneCatalog.generalIdentifier]?.hostedIdentifiers ?? [])
        #expect(!hosted.isEmpty)
        for pane in BundledTable.panes {
            #expect(pane.inGeneral == hosted.contains(pane.id), "\(pane.id)")
        }
    }

    @Test func refreshingOnThisMacRemovesNothing() {
        let refresh = SettingsPaneCatalog.bundled.refreshed(with: Self.scan)
        #expect(refresh.removed.isEmpty, "\(refresh.removed)")
        #expect(refresh.unconfirmed.isEmpty, "\(refresh.unconfirmed)")
        #expect(Self.scan.isComplete)
        print("[SettingsPanesKit] panes on this Mac with no usable name, not added: \(refresh.unnamed)")
        // Anything the Mac has that the table lacks is listed, not hidden.
        print("[SettingsPanesKit] panes on this Mac missing from the bundled table: \(refresh.added)")
        #expect(refresh.added.count <= 5, "\(refresh.added)")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: symbolListPath)))
    func symbolNamesArePublicSFSymbols() throws {
        let data = try #require(FileManager.default.contents(atPath: symbolListPath))
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let symbols = try #require((plist as? [String: Any])?["symbols"] as? [String: Any])
        let used = Set(SettingsPaneCatalog.bundled.destinations.map(\.symbolName))
        let unknown = used.filter { symbols[$0] == nil }.sorted()
        #expect(unknown.isEmpty, "not in the system symbol list: \(unknown)")
    }

    @Test func scanTimeIsMeasured() {
        let clock = ContinuousClock()
        var result = SettingsScanResult(extensions: [])
        let elapsed = clock.measure { result = SettingsExtensionScanner().scan() }
        print("[SettingsPanesKit] real scan: \(result.extensions.count) panes in \(elapsed)")
        #expect(!result.extensions.isEmpty)
    }
}
