import AppKit
import SwiftUI
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
import SearchKit
@testable import MonocleSettingsUI
@testable import MonocleWebSearch

/// An engine table in memory, with SearchKit's rules in the same plain words, so the Search
/// Engines page can be driven and drawn without the web-search module. Nothing is opened or fetched.
@MainActor
final class FakeEngines: SearchEngineSettingsSource {
    var engines: [SearchEngineRow]
    var fallbackEngineID: String? = "google"
    var rememberedSearchCount = 23
    var onChange: (@MainActor () -> Void)?
    /// Every call that changes something, in order ("enabled ebay false").
    var calls: [String] = []
    /// What the next change answers instead of doing it.
    var refusal: String?
    /// Keywords other features use.
    var otherKeywords: [String: String] = ["clip": "Clipboard History", "=": "Calculate"]

    static func row(_ id: String, _ name: String, _ keyword: String, _ url: String, _ hex: String, _ mono: String, dark: Bool = false,
                    enabled: Bool = true, suggestions: Bool = false, offers: Bool = true) -> SearchEngineRow {
        SearchEngineRow(id: id, name: name, keyword: keyword, urlTemplate: url,
                        tile: MonogramTile(colorHex: hex, monogram: mono, darkText: dark), isEnabled: enabled,
                        showsSuggestions: suggestions, offersSuggestions: offers)
    }

    /// A shipped engine's row exactly as the app shows it: SearchKit's name, keyword, address and
    /// colour, and the monogram as `WebSearchModel` draws it.
    static func shipped(_ id: String, enabled: Bool = true, offers: Bool = false) -> SearchEngineRow {
        let e = DefaultEngines.all.first { $0.id == id }!
        return SearchEngineRow(id: id, name: e.name, keyword: e.keyword, urlTemplate: e.urlTemplate,
                               tile: WebSearchModel.tile(of: e), isEnabled: enabled, showsSuggestions: false,
                               offersSuggestions: offers)
    }

    static let shipped: [SearchEngineRow] = [
        shipped("google", offers: true),
        shipped("wikipedia"),
        shipped("ebay"),
        shipped("youtube", offers: true),
        shipped("imdb", enabled: false),
        shipped("github"),
        shipped("mdn"),
        shipped("hackernews"),
        shipped("duckduckgo"),
        shipped("google-maps"),
    ]

    init(_ engines: [SearchEngineRow] = FakeEngines.shipped) { self.engines = engines }

    func problems(with draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem] {
        var out: [SearchEngineProblem] = []
        let name = draft.name.trimmingCharacters(in: .whitespaces)
        let keyword = draft.keyword.trimmingCharacters(in: .whitespaces).lowercased()
        if name.isEmpty { out.append(.init(.name, "Enter a name.")) }
        if keyword.isEmpty {
            out.append(.init(.keyword, "Enter a keyword."))
        } else if keyword.contains(" ") {
            out.append(.init(.keyword, "A keyword can’t contain spaces."))
        } else if let other = engines.first(where: { $0.id != id && $0.keyword.lowercased() == keyword }) {
            out.append(.init(.keyword, "“\(keyword)” is already the keyword of \(other.name)."))
        } else if let feature = otherKeywords[keyword] {
            out.append(.init(.keyword, "“\(keyword)” is already used by \(feature)."))
        }
        let url = draft.urlTemplate.trimmingCharacters(in: .whitespaces)
        if url.isEmpty {
            out.append(.init(.urlTemplate, "Enter a URL containing {searchTerms}."))
        } else if !(url.hasPrefix("https://") || url.hasPrefix("http://")) {
            out.append(.init(.urlTemplate, "The URL must start with https:// or http://."))
        } else if !url.contains("{searchTerms}") {
            out.append(.init(.urlTemplate, "The URL needs {searchTerms} where the typed text goes."))
        }
        if SearchEngineTiles.normalizedHex(draft.colorHex) == nil { out.append(.init(.color, "Choose a colour.")) }
        if draft.monogram.count > 2 { out.append(.init(.monogram, "A monogram has at most two letters.")) }
        return out
    }

    func previewURL(for draft: SearchEngineDraft, query: String) -> String? {
        let url = draft.urlTemplate.trimmingCharacters(in: .whitespaces)
        guard url.hasPrefix("http"), url.contains("{searchTerms}") else { return nil }
        return url.replacingOccurrences(of: "{searchTerms}", with: query.replacingOccurrences(of: " ", with: "+"))
    }

    private func change(_ call: String, _ body: () -> Void) -> String? {
        calls.append(call)
        if let refusal { return refusal }
        body()
        return nil
    }

    func save(_ draft: SearchEngineDraft, editing id: String?) -> [SearchEngineProblem] {
        calls.append("save \(id ?? "new") \(draft.name)")
        if let refusal { return [.init(.other, refusal)] }
        let problems = self.problems(with: draft, editing: id)
        guard problems.isEmpty else { return problems }
        let tile = self.tile(for: draft)
        if let id, let i = engines.firstIndex(where: { $0.id == id }) {
            engines[i].name = draft.name
            engines[i].keyword = draft.keyword
            engines[i].urlTemplate = draft.urlTemplate
            engines[i].tile = tile
        } else {
            engines.append(SearchEngineRow(id: "custom-\(engines.count)", name: draft.name, keyword: draft.keyword,
                                           urlTemplate: draft.urlTemplate, tile: tile, isBuiltIn: false))
        }
        return []
    }

    func remove(_ id: String) -> String? { change("remove \(id)") { engines.removeAll { $0.id == id } } }
    func setEnabled(_ enabled: Bool, for id: String) -> String? {
        change("enabled \(id) \(enabled)") { if let i = engines.firstIndex(where: { $0.id == id }) { engines[i].isEnabled = enabled } }
    }
    func setRemembersSearches(_ on: Bool, for id: String) -> String? {
        change("remember \(id) \(on)") { if let i = engines.firstIndex(where: { $0.id == id }) { engines[i].remembersSearches = on } }
    }
    func setShowsSuggestions(_ on: Bool, for id: String) -> String? {
        change("suggest \(id) \(on)") { if let i = engines.firstIndex(where: { $0.id == id }) { engines[i].showsSuggestions = on } }
    }
    func setFallbackEngine(_ id: String?) -> String? { change("fallback \(id ?? "none")") { fallbackEngineID = id } }
    /// What the next Restore Defaults says about keywords that were taken.
    var restoreNote: String?
    func restoreDefaults() -> SearchEngineRestoreResult {
        if let problem = change("restore", { engines = FakeEngines.shipped + engines.filter { !$0.isBuiltIn } }) {
            return SearchEngineRestoreResult(problem: problem)
        }
        return SearchEngineRestoreResult(note: restoreNote)
    }
    func clearSearchHistory() -> String? { change("clear") { rememberedSearchCount = 0 } }
}

/// The keywords of a fixture composition: what the real modules declare, without the modules.
@MainActor
func keywordProviders() -> [any Provider] {
    func p(_ id: String, _ keywords: [ProviderKeyword]) -> FixtureProvider {
        let f = FixtureProvider(id: ProviderID(rawValue: id), kind: .app, names: [])
        f.keywords = keywords
        return f
    }
    let ebay = ScopeToken(title: "eBay", tile: MonogramTile(colorHex: "#0064D2", monogram: "eB"))
    return [
        p("files", BrowseQuery.keywords),
        p("calc", [ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")]),
        p("emoji", [ProviderKeyword(prefix: ":", requiresSpace: false, exclusive: true, title: "Emoji & Symbols"),
                    ProviderKeyword(prefix: "emoji", requiresSpace: true, exclusive: false, title: "Emoji & Symbols")]),
        p("clipboard", [ProviderKeyword(prefix: "clip", requiresSpace: true, exclusive: false, title: "Clipboard History")]),
        p("ai", [ProviderKeyword(prefix: "ask", requiresSpace: true, exclusive: false, title: "Ask Claude or Gemini"),
                 ProviderKeyword(prefix: "claude", requiresSpace: true, exclusive: false, title: "Ask Claude")]),
        p("runningApps", [ProviderKeyword(prefix: "running", requiresSpace: true, exclusive: false, title: "Running Apps"),
                          ProviderKeyword(prefix: "quit", requiresSpace: true, exclusive: false, title: "Quit an App")]),
        p("websearch", [ProviderKeyword(prefix: "g", requiresSpace: true, exclusive: false, title: "Search Google"),
                        ProviderKeyword(prefix: "ebay", requiresSpace: true, exclusive: false, title: "Search eBay", scope: ebay)]),
    ]
}

/// Draws a SwiftUI page at `size` into a bitmap at 2x. No window is made and nothing is put on screen.
@MainActor
func renderPage<V: View>(_ view: V, size: CGSize, dark: Bool, file: StaticString = #filePath, line: UInt = #line) throws -> CGImage {
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    host.layoutSubtreeIfNeeded()
    // SwiftUI settles its layout over a turn of the run loop.
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), file: file, line: line)
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    return try XCTUnwrap(rep.cgImage, file: file, line: line)
}

/// Counts calls of a closure handed to a view.
@MainActor
final class Counter {
    var count = 0
}
