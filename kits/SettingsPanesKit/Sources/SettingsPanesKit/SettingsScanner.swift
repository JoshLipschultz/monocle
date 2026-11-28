import Foundation

/// Read-only file access the scanner needs. Inject a fake in tests.
public protocol SettingsFileReading: Sendable {
    /// Names (not paths) of the entries in a directory; throws if it cannot be listed.
    func entryNames(inDirectory path: String) throws -> [String]
    /// Contents of a file, or `nil` if it is missing or unreadable.
    func data(atPath path: String) -> Data?
}

/// `SettingsFileReading` over the real file system. It only lists directories
/// and reads files; it never writes, launches or opens anything.
public struct LocalSettingsFileReader: SettingsFileReading {
    public init() {}

    public func entryNames(inDirectory path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }

    public func data(atPath path: String) -> Data? {
        FileManager.default.contents(atPath: path)
    }
}

/// What the scanner read from one settings extension bundle.
public struct ScannedSettingsExtension: Sendable, Hashable {
    /// A searchable section declared in the extension's `.searchTerms` file.
    public struct Anchor: Sendable, Hashable {
        /// The key, used as the URL anchor.
        public let key: String
        /// English titles listed under the key.
        public let titles: [String]

        public init(key: String, titles: [String] = []) {
            self.key = key
            self.titles = titles
        }
    }

    /// `CFBundleIdentifier`: the pane identifier used in the URL.
    public let identifier: String
    /// Path of the `.appex` bundle.
    public let bundlePath: String
    /// Best English name found: `InfoPlist.loctable`, then
    /// `en.lproj/InfoPlist.strings`, then the Info.plist itself.
    public let displayName: String
    /// `true` when `displayName` came from a localisation table rather than
    /// the raw Info.plist (whose value is often an internal name such as
    /// "PowerPreferences"). A refresh never uses an unlocalised name as a title.
    public let displayNameIsLocalized: Bool
    /// `allowsXAppleSystemPreferencesURLScheme` from the Info.plist.
    public let allowsURLScheme: Bool
    /// Pre-Ventura preference-pane bundle identifiers.
    public let legacyIdentifiers: [String]
    /// Pre-Ventura `.prefPane` bundle names.
    public let legacyPrefPaneNames: [String]
    /// `url_alias` identifiers the pane also answers to.
    public let urlAliases: [String]
    /// `alt_name` values, then the `sidebar-name` of each sidebar
    /// representation. A sidebar name given as a localisation key
    /// (`BATTERY_PREF_TITLE`) is resolved through the bundle's English
    /// `Localizable` table and left out if that fails.
    public let alternateNames: [String]
    /// Identifiers of panes hosted inside this one (General's list).
    public let hostedIdentifiers: [String]
    /// Scene names (`pane:scene` identifiers), e.g. "icloud".
    public let scenes: [String]
    /// `com.apple.graphic-icon.*` icon type: the one in `CFBundleIcons`, or
    /// else the sidebar icon type when every representation names the same
    /// one. `nil` when the pane has none or has several (see
    /// `sidebarIconTypes`).
    public let graphicIconType: String?
    /// Distinct `sidebar-iconUTTypeIdentifier` values of the pane's sidebar
    /// representations, in Info.plist order. A pane with several picks one
    /// with a predicate the scanner does not evaluate: Battery lists
    /// `…energy` for Macs without a battery and `…battery` for Macs with one.
    public let sidebarIconTypes: [String]
    /// Sections from the English `.searchTerms` file, sorted by key.
    public let anchors: [Anchor]

    /// Memberwise initialiser, for fakes and for scanners written elsewhere.
    public init(
        identifier: String,
        bundlePath: String = "",
        displayName: String,
        displayNameIsLocalized: Bool = true,
        allowsURLScheme: Bool = true,
        legacyIdentifiers: [String] = [],
        legacyPrefPaneNames: [String] = [],
        urlAliases: [String] = [],
        alternateNames: [String] = [],
        hostedIdentifiers: [String] = [],
        scenes: [String] = [],
        graphicIconType: String? = nil,
        sidebarIconTypes: [String] = [],
        anchors: [Anchor] = []
    ) {
        self.identifier = identifier
        self.bundlePath = bundlePath
        self.displayName = displayName
        self.displayNameIsLocalized = displayNameIsLocalized
        self.allowsURLScheme = allowsURLScheme
        self.legacyIdentifiers = legacyIdentifiers
        self.legacyPrefPaneNames = legacyPrefPaneNames
        self.urlAliases = urlAliases
        self.alternateNames = alternateNames
        self.hostedIdentifiers = hostedIdentifiers
        self.scenes = scenes
        self.graphicIconType = graphicIconType
        self.sidebarIconTypes = sidebarIconTypes
        self.anchors = anchors
    }
}

/// A problem met while scanning. Scanning never fails as a whole because of
/// one bad bundle.
public struct SettingsScanIssue: Sendable, Hashable {
    public enum Reason: Sendable, Hashable {
        case unreadableDirectory
        case unreadableInfoPlist
        case malformedExtensionList
        case extensionListTargetNotAllowed
        case missingIdentifier
        case duplicateIdentifier
    }
    public let path: String
    public let reason: Reason
}

/// The outcome of one scan.
public struct SettingsScanResult: Sendable, Hashable {
    /// Settings extensions found, sorted by identifier.
    public let extensions: [ScannedSettingsExtension]
    public let issues: [SettingsScanIssue]

    /// `false` when something could not be read (a folder, a bundle's
    /// Info.plist, an extension list or a target it names), so a pane missing
    /// from `extensions` may still be installed. A refresh then removes no
    /// pane for being absent.
    public var isComplete: Bool {
        !issues.contains { issue in
            switch issue.reason {
            case .unreadableDirectory, .unreadableInfoPlist, .malformedExtensionList, .extensionListTargetNotAllowed:
                return true
            case .missingIdentifier, .duplicateIdentifier:
                return false
            }
        }
    }

    public init(extensions: [ScannedSettingsExtension], issues: [SettingsScanIssue] = []) {
        self.extensions = extensions
        self.issues = issues
    }
}

/// Finds the settings panes installed on this Mac.
public protocol SettingsPaneScanning: Sendable {
    func scan() -> SettingsScanResult
}

/// Scans ExtensionKit extension folders for System Settings panes by reading
/// each bundle's `Info.plist` and English resources. Read-only.
///
/// Cost: one directory listing plus one small plist per bundle (about 290 on
/// macOS 27.2) and two more files per settings pane; tens of milliseconds.
/// Run it off the main thread, never per keystroke.
public struct SettingsExtensionScanner: SettingsPaneScanning {
    /// The folder macOS keeps system ExtensionKit extensions in.
    public static let systemExtensionDirectory = "/System/Library/ExtensionKit/Extensions"
    /// The extension point every System Settings pane declares.
    public static let settingsExtensionPoint = "com.apple.Settings.extension.ui"

    private let reader: any SettingsFileReading
    private let directories: [String]
    private let listTargetPrefixes: [String]

    /// - Parameters:
    ///   - reader: file access; defaults to the real file system.
    ///   - directories: folders holding `.appex` bundles and `.appexlist` files.
    ///   - extensionListTargetPrefixes: an `.appexlist` file names bundles
    ///     that live elsewhere (the Passwords pane is in a cryptex); only
    ///     targets under one of these prefixes are followed.
    public init(
        reader: any SettingsFileReading = LocalSettingsFileReader(),
        directories: [String] = [SettingsExtensionScanner.systemExtensionDirectory],
        extensionListTargetPrefixes: [String] = ["/System/"]
    ) {
        self.reader = reader
        self.directories = directories
        self.listTargetPrefixes = extensionListTargetPrefixes
    }

    public func scan() -> SettingsScanResult {
        var issues: [SettingsScanIssue] = []
        var found: [String: ScannedSettingsExtension] = [:]

        for directory in directories {
            let names: [String]
            do {
                names = try reader.entryNames(inDirectory: directory).sorted()
            } catch {
                issues.append(.init(path: directory, reason: .unreadableDirectory))
                continue
            }
            var bundlePaths: [String] = []
            for name in names {
                let path = Self.join(directory, name)
                if name.hasSuffix(".appex") {
                    bundlePaths.append(path)
                } else if name.hasSuffix(".appexlist") {
                    bundlePaths.append(contentsOf: listTargets(at: path, issues: &issues))
                }
            }
            for bundlePath in bundlePaths {
                guard let scanned = scanBundle(at: bundlePath, issues: &issues) else { continue }
                if found[scanned.identifier] != nil {
                    issues.append(.init(path: bundlePath, reason: .duplicateIdentifier))
                } else {
                    found[scanned.identifier] = scanned
                }
            }
        }
        return SettingsScanResult(
            extensions: found.values.sorted { $0.identifier < $1.identifier },
            issues: issues)
    }

    // MARK: - Reading

    private static func join(_ directory: String, _ name: String) -> String {
        directory.hasSuffix("/") ? directory + name : directory + "/" + name
    }

    private func plist(atPath path: String) -> Any? {
        guard let data = reader.data(atPath: path), !data.isEmpty, data.count < 64 << 20
        else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)
    }

    private func listTargets(at path: String, issues: inout [SettingsScanIssue]) -> [String] {
        guard let root = plist(atPath: path) as? [String: Any],
              let extensions = root["AppExtensions"] as? [String: Any]
        else {
            issues.append(.init(path: path, reason: .malformedExtensionList))
            return []
        }
        var targets: [String] = []
        for target in extensions.keys.sorted() {
            let allowed = target.hasSuffix(".appex")
                && !target.contains("/../")
                && listTargetPrefixes.contains { target.hasPrefix($0) }
            if allowed {
                targets.append(target)
            } else {
                issues.append(.init(path: path, reason: .extensionListTargetNotAllowed))
            }
        }
        return targets
    }

    private static func strings(_ value: Any?) -> [String] {
        if let one = value as? String { return one.isEmpty ? [] : [one] }
        if let many = value as? [Any] { return many.compactMap { $0 as? String }.filter { !$0.isEmpty } }
        return []
    }

    private func scanBundle(at bundlePath: String, issues: inout [SettingsScanIssue]) -> ScannedSettingsExtension? {
        let contents = Self.join(bundlePath, "Contents")
        guard let info = plist(atPath: Self.join(contents, "Info.plist")) as? [String: Any] else {
            issues.append(.init(path: bundlePath, reason: .unreadableInfoPlist))
            return nil
        }
        guard let exAttributes = info["EXAppExtensionAttributes"] as? [String: Any],
              exAttributes["EXExtensionPointIdentifier"] as? String == Self.settingsExtensionPoint
        else { return nil }  // some other kind of extension: not an issue
        guard let identifier = info["CFBundleIdentifier"] as? String, !identifier.isEmpty else {
            issues.append(.init(path: bundlePath, reason: .missingIdentifier))
            return nil
        }
        let attributes = exAttributes["SettingsExtensionAttributes"] as? [String: Any] ?? [:]
        let resources = Self.join(contents, "Resources")

        // Name: localisation table, then English strings, then the raw plist.
        var displayName = ""
        var localized = false
        if let table = plist(atPath: Self.join(resources, "InfoPlist.loctable")) as? [String: Any],
           let english = table["en"] as? [String: Any],
           let name = english["CFBundleDisplayName"] as? String ?? english["CFBundleName"] as? String,
           !name.isEmpty {
            displayName = name
            localized = true
        } else if let english = plist(atPath: Self.join(resources, "en.lproj/InfoPlist.strings")) as? [String: Any],
                  let name = english["CFBundleDisplayName"] as? String ?? english["CFBundleName"] as? String,
                  !name.isEmpty {
            displayName = name
            localized = true
        } else {
            displayName = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (info["CFBundleName"] as? String) ?? ""
        }

        var alternateNames = Self.strings(attributes["alt_name"])
        var scenes: [String] = []
        if let sceneTable = attributes["scenes"] as? [String: Any] { scenes = sceneTable.keys.sorted() }
        var sidebarIconTypes: [String] = []
        if let representations = attributes["representations"] as? [Any] {
            // Read at most once, and only if a sidebar name is a localisation key.
            var englishStrings: [String: Any]?
            for case let representation as [String: Any] in representations {
                if let icon = representation["sidebar-iconUTTypeIdentifier"] as? String,
                   !icon.isEmpty, !sidebarIconTypes.contains(icon) {
                    sidebarIconTypes.append(icon)
                }
                guard var name = representation["sidebar-name"] as? String, !name.isEmpty else { continue }
                if !name.contains(where: \.isLowercase) {
                    // A key such as BATTERY_PREF_TITLE: look it up, or leave it out.
                    if englishStrings == nil { englishStrings = englishLocalizable(inResources: resources) }
                    guard let resolved = englishStrings?[name] as? String, !resolved.isEmpty else { continue }
                    name = resolved
                }
                if !alternateNames.contains(name) { alternateNames.append(name) }
            }
        }

        var anchors: [ScannedSettingsExtension.Anchor] = []
        if let file = attributes["searchTermsFileName"] as? String, !file.isEmpty, !file.contains("/"),
           let terms = plist(atPath: Self.join(resources, "en.lproj/\(file).searchTerms")) as? [String: Any] {
            for key in terms.keys.sorted() where !key.isEmpty {
                var titles: [String] = []
                if let entry = terms[key] as? [String: Any], let rows = entry["localizableStrings"] as? [Any] {
                    for case let row as [String: Any] in rows {
                        if let title = row["title"] as? String, !title.isEmpty { titles.append(title) }
                    }
                }
                anchors.append(.init(key: key, titles: titles))
            }
        }

        var graphicIconType: String?
        if let icons = info["CFBundleIcons"] as? [String: Any],
           let graphic = icons["ISGraphicIconConfiguration"] as? [String: Any] {
            graphicIconType = graphic["ISTypeIdentifier"] as? String
        }
        if graphicIconType == nil, sidebarIconTypes.count == 1 { graphicIconType = sidebarIconTypes[0] }

        return ScannedSettingsExtension(
            identifier: identifier,
            bundlePath: bundlePath,
            displayName: displayName,
            displayNameIsLocalized: localized,
            allowsURLScheme: attributes["allowsXAppleSystemPreferencesURLScheme"] as? Bool ?? false,
            legacyIdentifiers: Self.strings(attributes["legacyBundleIdentifier"]),
            legacyPrefPaneNames: Self.strings(attributes["legacyPrefPaneBundleName"]),
            urlAliases: Self.strings(attributes["url_alias"]),
            alternateNames: alternateNames,
            hostedIdentifiers: Self.strings(attributes["hosted_bundles"]),
            scenes: scenes,
            graphicIconType: graphicIconType,
            sidebarIconTypes: sidebarIconTypes,
            anchors: anchors)
    }

    /// The bundle's English `Localizable` strings: `Localizable.loctable`
    /// (one table per language), else `en.lproj/Localizable.strings`.
    private func englishLocalizable(inResources resources: String) -> [String: Any] {
        if let table = plist(atPath: Self.join(resources, "Localizable.loctable")) as? [String: Any],
           let english = table["en"] as? [String: Any] {
            return english
        }
        return plist(atPath: Self.join(resources, "en.lproj/Localizable.strings")) as? [String: Any] ?? [:]
    }
}
