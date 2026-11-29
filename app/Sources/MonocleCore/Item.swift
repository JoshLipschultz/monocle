import Foundation

/// Names a provider ("apps", "files", "calc"). Part of every item id.
public struct ProviderID: Hashable, Codable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// Identity of an item. It must be STABLE across reindexing and relaunches,
/// because the learning store persists it: use the provider id plus something
/// durable such as the file path, never an engine slot or an array index.
public struct ItemID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let provider: ProviderID
    public let key: String
    public init(provider: ProviderID, key: String) { self.provider = provider; self.key = key }
    public var description: String { "\(provider.rawValue):\(key)" }
}

/// What an item is. Actions are registered per kind. Extensible: any module can
/// mint its own kind with `ItemKind("my.kind")`.
public struct ItemKind: Hashable, Codable, Sendable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let app: ItemKind = "app"
    public static let file: ItemKind = "file"
    public static let folder: ItemKind = "folder"
    public static let calculation: ItemKind = "calculation"
    public static let webSearch: ItemKind = "webSearch"
    public static let clipboard: ItemKind = "clipboard"
    /// A row of the action list (Tab).
    public static let action: ItemKind = "action"
    /// An inline answer or plain text row (currency, a message).
    public static let text: ItemKind = "text"
    /// Why text found nothing ("Files aren’t searched", "Still indexing"): a row a provider adds
    /// through `Provider.noMatchRows`, at most one per query (SPEC 24). Its subtitle is the next
    /// step ("Turn on in Settings…"); the module that issues it registers its actions.
    public static let noMatchReason: ItemKind = "monocle.reason"
    /// A developer project: a folder that holds a git repository (MonocleProjects). Browsed into
    /// with the right arrow like a folder.
    public static let project: ItemKind = "project"
    /// One of the user's Shortcuts (MonocleShortcuts).
    public static let shortcut: ItemKind = "shortcut"
}

/// How the row's icon is found. Resolved by the UI's icon cache off the
/// keystroke path; a row whose icon is not ready shows the theme's placeholder.
public enum ItemIcon: Hashable, Codable, Sendable {
    case none
    /// The Finder icon of the file, folder or bundle at this path.
    case fileIcon(path: String)
    /// An SF Symbol name.
    case symbol(String)
    /// A character drawn in the icon's place: an emoji ("👍", in its own colours) or a plain
    /// symbol character ("⌘", in the row's text colour).
    case glyph(String)
    /// A generated tile: a continuous squircle in a colour with a one- or two-letter
    /// monogram (a search engine's icon, SPEC 16). Drawn locally; nothing is fetched.
    /// (Indirect, so an icon, and with it every `Item`, stays as small as it was.)
    indirect case tile(MonogramTile)
}

/// A rounded tile in a colour with a short monogram on it: how a search engine is pictured
/// (SPEC 16, DESIGN 4), in a row (32 pt) and in the field's scope token (20 pt). The UI draws
/// it (`TileDrawing` in MonocleUI); Core only carries the values.
public struct MonogramTile: Hashable, Codable, Sendable {
    /// sRGB as "#RRGGBB" (or "#RGB"). A value that does not parse is drawn grey.
    public var colorHex: String
    /// One or two characters ("G", "eB"); longer text is cut to two when drawn.
    public var monogram: String
    /// The monogram is drawn dark (#1D1D1F) instead of white, for a light tile colour
    /// (SearchKit's `textStyle`, chosen by contrast).
    public var darkText: Bool

    public init(colorHex: String, monogram: String, darkText: Bool = false) {
        self.colorHex = colorHex
        self.monogram = monogram
        self.darkText = darkText
    }
}

/// A row that can take the launcher into a search scope (SPEC 16) when Tab is pressed on it:
/// an engine's own row ("eBay", "Search eBay"), a fallback row ("Search Google for “cats”").
/// It names a scope a provider declared (`ProviderKeyword.scope`) by the provider and the
/// keyword's DECLARED prefix, and carries the text to put in the scoped field: "" for an
/// engine row, the typed text for a fallback row. The row shows "Tab ⇥" in its hint column
/// instead of its Command-digit. A reference that names no declared scope is ignored (Tab
/// opens the row's actions as usual).
public final class ScopeEntry: Hashable, Codable, Sendable, CustomStringConvertible {
    public let provider: ProviderID
    /// The keyword as the provider declares it ("ebay"), not as the user may have renamed it.
    public let keyword: String
    /// What the scoped field starts with.
    public let text: String

    // A class with constant fields, so that an `Item` (copied many times per keystroke) grows by
    // one reference and not by three strings; it behaves as a value all the same.
    public init(provider: ProviderID, keyword: String, text: String = "") {
        self.provider = provider
        self.keyword = keyword
        self.text = text
    }

    public static func == (a: ScopeEntry, b: ScopeEntry) -> Bool {
        a === b || (a.provider == b.provider && a.keyword == b.keyword && a.text == b.text)
    }
    public func hash(into h: inout Hasher) {
        h.combine(provider)
        h.combine(keyword)
        h.combine(text)
    }
    public var description: String { "\(provider.rawValue):\(keyword) “\(text)”" }
}

public enum ItemPayload: Hashable, Codable, Sendable {
    case none
    /// A file, folder or bundle on disk.
    case file(URL)
    /// A web or app URL (https:, claude:, ...). Never opened by anything but an action through `ActionHost`.
    case url(URL)
    case text(String)

    public var fileURL: URL? { if case .file(let u) = self { return u } else { return nil } }
    public var url: URL? {
        switch self {
        case .file(let u), .url(let u): return u
        default: return nil
        }
    }
    public var text: String? { if case .text(let s) = self { return s } else { return nil } }
}

/// One result row. Plain data, so it tolerates non-file content (an inline answer).
public struct Item: Identifiable, Hashable, Codable, Sendable {
    public var id: ItemID
    public var kind: ItemKind
    public var title: String
    public var subtitle: String
    public var icon: ItemIcon
    public var payload: ItemPayload
    /// Tab on this row enters a search scope instead of opening its actions (SPEC 16). nil
    /// for nearly every row.
    public var scopeEntry: ScopeEntry?

    public init(id: ItemID, kind: ItemKind, title: String, subtitle: String = "", icon: ItemIcon = .none,
                payload: ItemPayload = .none, scopeEntry: ScopeEntry? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.payload = payload
        self.scopeEntry = scopeEntry
    }

    public var providerID: ProviderID { id.provider }
}
