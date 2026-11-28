import Foundation

/// One place in System Settings that can be jumped to: a whole pane
/// ("Bluetooth") or a well-known section inside one
/// ("Privacy & Security › Full Disk Access").
///
/// A destination is a plain value. The kit never opens anything: the caller
/// hands `url` to its own URL opener.
public struct SettingsDestination: Sendable, Hashable, Identifiable {
    /// What the destination is.
    public enum Kind: Sendable, Hashable {
        /// A whole settings pane (one settings extension).
        case pane
        /// A section or sub-page inside a pane, addressed with an anchor.
        case section
    }

    /// Where the deep link comes from. Nothing in this kit was ever opened,
    /// so every case is "derived, not verified by opening".
    public enum Provenance: Sendable, Hashable {
        /// Pane identifier is the `CFBundleIdentifier` of a settings extension
        /// whose Info.plist sets `allowsXAppleSystemPreferencesURLScheme`.
        case extensionIdentifier
        /// Anchor is a key of the pane's `.searchTerms` file. That the URL
        /// handler accepts it as `?anchor` is an inference.
        case searchTermsAnchor
        /// Identifier form `pane:scene`, as System Settings' own sidebar index
        /// and the pane's `scenes` dictionary spell it.
        case sidebarScene
        /// Not in the bundled table: found by a scanner at run time.
        case scannedExtension
    }

    /// Stable identifier: the URL payload after the scheme, for example
    /// `com.apple.BluetoothSettings` or
    /// `com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles`.
    public let id: String
    /// Bundle identifier of the settings extension that owns the pane.
    public let paneIdentifier: String
    /// Anchor (or scene name) inside the pane; `nil` for a whole pane.
    public let anchor: String?
    public let kind: Kind
    /// Display title, e.g. "Bluetooth" or "Full Disk Access".
    public let title: String
    /// Where it lives, e.g. "System Settings › Privacy & Security".
    public let subtitle: String
    /// Extra names it answers to (old names, synonyms). Display form.
    public let keywords: [String]
    /// A public SF Symbol name chosen as an icon hint.
    public let symbolName: String
    /// The `com.apple.graphic-icon.*` type the extension's own Info.plist
    /// names for its icon, where it has one. A hint only.
    public let graphicIconType: String?
    /// The deep link: `x-apple.systempreferences:<id>`.
    public let url: URL
    /// The same destination spelled with the pre-Ventura preference-pane
    /// identifier, where the extension declares one. An alternate to try if
    /// `url` does not land.
    public let legacyURL: URL?
    public let provenance: Provenance
    /// Set when the pane is only shown on some hardware or accounts
    /// (a mouse must be connected, an optical drive present, …).
    public let availabilityNote: String?

    /// The URL scheme System Settings registers.
    public static let scheme = "x-apple.systempreferences"
    /// Subtitle of a top-level pane.
    public static let rootSubtitle = "System Settings"

    /// Builds a destination. Returns `nil` when the identifier or anchor
    /// cannot form a URL (empty identifier, characters a URL cannot carry).
    public init?(
        paneIdentifier: String,
        anchor: String? = nil,
        anchorIsScene: Bool = false,
        title: String,
        subtitle: String = SettingsDestination.rootSubtitle,
        keywords: [String] = [],
        symbolName: String = "gearshape",
        graphicIconType: String? = nil,
        legacyPaneIdentifier: String? = nil,
        provenance: Provenance,
        availabilityNote: String? = nil
    ) {
        guard let payload = Self.payload(pane: paneIdentifier, anchor: anchor, scene: anchorIsScene),
              let url = URL(string: Self.scheme + ":" + payload),
              !title.isEmpty
        else { return nil }
        var legacyURL: URL?
        if let legacyPaneIdentifier,
           let legacy = Self.payload(pane: legacyPaneIdentifier, anchor: anchor, scene: anchorIsScene) {
            legacyURL = URL(string: Self.scheme + ":" + legacy)
        }
        self.id = Self.rawID(pane: paneIdentifier, anchor: anchor, scene: anchorIsScene)
        self.paneIdentifier = paneIdentifier
        self.anchor = anchor
        self.kind = anchor == nil ? .pane : .section
        self.title = title
        self.subtitle = subtitle
        self.keywords = keywords
        self.symbolName = symbolName
        self.graphicIconType = graphicIconType
        self.url = url
        self.legacyURL = legacyURL
        self.provenance = provenance
        self.availabilityNote = availabilityNote
    }

    private static let identifierAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.-_")

    private static func rawID(pane: String, anchor: String?, scene: Bool) -> String {
        guard let anchor else { return pane }
        return pane + (scene ? ":" : "?") + anchor
    }

    private static func payload(pane: String, anchor: String?, scene: Bool) -> String? {
        guard !pane.isEmpty,
              pane.unicodeScalars.allSatisfy(identifierAllowed.contains)
        else { return nil }
        guard let anchor else { return pane }
        guard !anchor.isEmpty else { return nil }
        if scene {
            guard anchor.unicodeScalars.allSatisfy(identifierAllowed.contains) else { return nil }
            return pane + ":" + anchor
        }
        guard let encoded = anchor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        else { return nil }
        return pane + "?" + encoded
    }
}
