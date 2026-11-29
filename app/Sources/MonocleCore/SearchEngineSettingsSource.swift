import Foundation

// The seam between the Search Engines page of the Index & Keywords window (MonocleSettingsUI)
// and what keeps the engine table (MonocleWebSearch, over SearchKit's `SearchEngineStore` and
// `SearchHistoryStore`). Neither module can see the other, so the web-search module publishes a
// `SearchEngineSettingsSource` with `registrar.provide(SearchEngineSettingsSource.self, source)`
// in `register`, and the page looks it up each time the window opens. Without one (a composition
// with no web search) the page says so. Every type here is plain data.

/// One engine as the table shows it.
public struct SearchEngineRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// The keyword as the engine table stores it ("ebay").
    public var keyword: String
    /// The URL with `{searchTerms}` where the typed text goes.
    public var urlTemplate: String
    /// The tile drawn for the engine (its colour, monogram, and whether the monogram is dark).
    public var tile: MonogramTile
    /// The engine answers its keyword. Off: it is kept in the table but typing its keyword does nothing.
    public var isEnabled: Bool
    /// Searches made with it are kept on this Mac and shown in its scope (SPEC 16). Default on.
    public var remembersSearches: Bool
    /// Each keystroke in its scope is sent to the site for suggestions. Default off.
    public var showsSuggestions: Bool
    /// The site offers suggestions at all; without them the switch is dimmed.
    public var offersSuggestions: Bool
    /// One of the engines Monocle comes with (Restore Defaults puts it back as shipped).
    public var isBuiltIn: Bool

    public init(id: String, name: String, keyword: String, urlTemplate: String, tile: MonogramTile, isEnabled: Bool = true,
                remembersSearches: Bool = true, showsSuggestions: Bool = false, offersSuggestions: Bool = false,
                isBuiltIn: Bool = true) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.urlTemplate = urlTemplate
        self.tile = tile
        self.isEnabled = isEnabled
        self.remembersSearches = remembersSearches
        self.showsSuggestions = showsSuggestions
        self.offersSuggestions = offersSuggestions
        self.isBuiltIn = isBuiltIn
    }
}

/// What the Edit sheet holds while the user types: everything about an engine that is typed.
public struct SearchEngineDraft: Equatable, Sendable {
    public var name: String
    public var keyword: String
    public var urlTemplate: String
    /// sRGB "#RRGGBB".
    public var colorHex: String
    public var monogram: String

    public init(name: String = "", keyword: String = "", urlTemplate: String = "", colorHex: String = "#8E8E93", monogram: String = "") {
        self.name = name
        self.keyword = keyword
        self.urlTemplate = urlTemplate
        self.colorHex = colorHex
        self.monogram = monogram
    }

    public init(_ row: SearchEngineRow) {
        self.init(name: row.name, keyword: row.keyword, urlTemplate: row.urlTemplate, colorHex: row.tile.colorHex,
                  monogram: row.tile.monogram)
    }
}

/// Why a draft cannot be saved, said about one of its fields in a full sentence
/// ("The URL needs {searchTerms} where the typed text goes.").
public struct SearchEngineProblem: Equatable, Sendable {
    public enum Field: String, Sendable, CaseIterable { case name, keyword, urlTemplate, color, monogram, other }
    public var field: Field
    public var message: String
    public init(_ field: Field, _ message: String) {
        self.field = field
        self.message = message
    }
}

/// The engine table, for the Search Engines page. Every call happens on the main actor when the
/// user does something in the window; nothing is called while the window is closed. Every change
/// is saved at once (no Save button); a method that can be refused returns the reason as a
/// sentence, or nil when it was done.
@MainActor
public protocol SearchEngineSettingsSource: AnyObject {
    /// In table order.
    var engines: [SearchEngineRow] { get }
    /// The engine offered under the results for any text ("Search Google for “…”"), or nil for none.
    var fallbackEngineID: String? { get }
    /// How many searches are remembered, on every engine.
    var rememberedSearchCount: Int { get }

    /// Problems with a draft, for the sheet to show as it is typed (SearchKit's validation and
    /// the app-wide keyword clashes, in plain words). `editing` is the engine being edited, nil
    /// for a new one. Empty: the draft can be saved.
    func problems(with draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem]
    /// The address a search for `query` would open with this draft, or nil while the URL is not valid.
    func previewURL(for draft: SearchEngineDraft, query: String) -> String?
    /// The tile a draft would get: its colour and monogram, and whether the monogram reads
    /// better dark. Nil fields of the draft (an empty monogram) take the derived value.
    func tile(for draft: SearchEngineDraft) -> MonogramTile

    /// Adds (`editing` nil) or changes an engine. Returns the problems, and changes nothing,
    /// when it is refused.
    func save(_ draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem]
    func remove(_ id: String) -> String?
    func setEnabled(_ enabled: Bool, for id: String) -> String?
    func setRemembersSearches(_ on: Bool, for id: String) -> String?
    func setShowsSuggestions(_ on: Bool, for id: String) -> String?
    func setFallbackEngine(_ id: String?) -> String?
    /// Puts back the engines Monocle comes with, as shipped; engines the user added are kept. A
    /// shipped engine whose keyword is now someone else's is given another, and the result says so.
    func restoreDefaults() -> SearchEngineRestoreResult
    /// Forgets every remembered search on every engine.
    func clearSearchHistory() -> String?

    /// Called on the main actor when the table changed by itself (a hand edit read again). One
    /// listener: the page sets it while it is open.
    var onChange: (@MainActor () -> Void)? { get set }
}

/// What Restore Defaults did, for the line under the engine table.
public struct SearchEngineRestoreResult: Equatable, Sendable {
    /// Why nothing was restored, in a sentence; nil when it was done.
    public var problem: String?
    /// One sentence on the shipped engines that could not have their own keyword back and what
    /// they have instead ("“w” is used by My Wiki, so Wikipedia’s keyword is now “w2”."); nil
    /// when every engine got its own.
    public var note: String?

    public init(problem: String? = nil, note: String? = nil) {
        self.problem = problem
        self.note = note
    }
}

public extension SearchEngineSettingsSource {
    /// A tile from the draft alone: the colour as typed (grey when it does not parse), the
    /// monogram as typed or the name's first letter, and a dark monogram on a light colour.
    func tile(for draft: SearchEngineDraft) -> MonogramTile { SearchEngineTiles.tile(for: draft) }
}

/// Tiles worked out without SearchKit, for a source that has no opinion and for the sheet's preview.
public enum SearchEngineTiles {
    public static func tile(for draft: SearchEngineDraft) -> MonogramTile {
        let monogram = draft.monogram.trimmingCharacters(in: .whitespaces)
        let fallback = draft.name.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
        let hex = normalizedHex(draft.colorHex) ?? "#8E8E93"
        return MonogramTile(colorHex: hex, monogram: monogram.isEmpty ? fallback : String(monogram.prefix(2)),
                            darkText: prefersDarkText(hex))
    }

    /// "#RGB" or "#RRGGBB" (with or without "#") as "#RRGGBB", upper case; nil when it is not one.
    public static func normalizedHex(_ text: String) -> String? {
        var h = text.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.allSatisfy(\.isHexDigit) else { return nil }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 else { return nil }
        return "#" + h.uppercased()
    }

    /// The red, green and blue parts of a colour, 0...1; nil when it is not one.
    public static func components(_ hex: String) -> (Double, Double, Double)? {
        guard let h = normalizedHex(hex), let v = UInt32(h.dropFirst(), radix: 16) else { return nil }
        return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
    }

    /// WCAG relative luminance of an sRGB colour.
    public static func luminance(_ hex: String) -> Double {
        guard let (r, g, b) = components(hex) else { return 0.5 }
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// The monogram is drawn dark (#1D1D1F) when that contrasts more with the tile than white does.
    public static func prefersDarkText(_ hex: String) -> Bool {
        let l = luminance(hex)
        let dark = 0.0122   // #1D1D1F
        let onWhite = 1.05 / (l + 0.05)
        let onDark = (l + 0.05) / (dark + 0.05)
        return onDark > onWhite
    }
}
