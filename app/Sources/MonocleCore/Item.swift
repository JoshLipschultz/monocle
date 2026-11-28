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

    public init(id: ItemID, kind: ItemKind, title: String, subtitle: String = "", icon: ItemIcon = .none,
                payload: ItemPayload = .none) {
        self.id = id
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.payload = payload
    }

    public var providerID: ProviderID { id.provider }
}
