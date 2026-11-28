import Foundation

/// The per-engine switches of SPEC §16, resolved to their effective values.
public struct SearchEngineSettings: Sendable, Equatable {
    /// Live suggestions from the site. Default **false** for every engine,
    /// shipped or added. When true, the app sends every keystroke typed in
    /// this engine's mode to the site's suggestions address (the setting's
    /// label should say so). SearchKit itself never fetches anything.
    public var suggestionsEnabled: Bool
    /// Recent searches kept on this Mac. Default true. While false,
    /// `SearchHistoryStore` stores nothing for the engine.
    public var historyEnabled: Bool
    /// Offered as "Search X for …" under every query. Default: Google only
    /// (`DefaultEngines.defaultFallbackIDs`).
    public var includedInFallbacks: Bool

    public init(suggestionsEnabled: Bool = false, historyEnabled: Bool = true, includedInFallbacks: Bool = false) {
        self.suggestionsEnabled = suggestionsEnabled
        self.historyEnabled = historyEnabled
        self.includedInFallbacks = includedInFallbacks
    }

    /// The note to show beside the suggestions switch.
    public static let suggestionsPrivacyNote =
        "When on, each letter you type in this search is sent to the site to fetch suggestions."
}

extension SearchTable {
    /// The effective settings of an engine, or nil for an unknown id.
    /// `includedInFallbacks` reflects `fallbackIDs`, which leaves out an
    /// engine whose template is invalid.
    public func settings(for engineID: String) -> SearchEngineSettings? {
        guard let engine = engine(id: engineID) else { return nil }
        return SearchEngineSettings(
            suggestionsEnabled: engine.isSuggestionsEnabled,
            historyEnabled: engine.isHistoryEnabled,
            includedInFallbacks: fallbackIDs.contains(engineID))
    }

    /// The suggestions URL only when the engine's suggestions switch is on.
    /// The app should call this one; `suggestionsURL(engineID:query:)`
    /// ignores the switch and is kept for compatibility.
    public func suggestionsURLIfEnabled(engineID: String, query: String) -> URL? {
        guard engine(id: engineID)?.isSuggestionsEnabled == true else { return nil }
        return suggestionsURL(engineID: engineID, query: query)
    }
}

extension SearchEngineStore {
    /// Turns live suggestions on or off for one engine. Stored with the
    /// engine (as an override for a shipped default); off is the default and
    /// is stored as "no change".
    public func setSuggestionsEnabled(_ enabled: Bool, engineID: String) throws {
        try modify(engineID: engineID) { $0.suggestionsEnabled = enabled ? true : nil }
    }

    /// Turns search history on or off for one engine (default on). This
    /// form does not touch `SearchHistoryStore`: turning off leaves the
    /// stored searches (and a stale engine value could still record) until
    /// `history.prune(keeping:)`; turning on after the three-argument form
    /// turned it off leaves the history store refusing until `prune` or
    /// `history.setEnabled(true, …)`. Prefer
    /// `setHistoryEnabled(_:engineID:history:)`.
    public func setHistoryEnabled(_ enabled: Bool, engineID: String) throws {
        try modify(engineID: engineID) { $0.historyEnabled = enabled ? nil : false }
    }

    /// Turns search history on or off here and in `history`, which keeps
    /// its own persisted switch (so a stale engine value cannot record) and,
    /// when turning it off, deletes the engine's stored searches. The engine
    /// switch is saved first; if `history` then fails the error is thrown
    /// (the next refused `record` or `prune(keeping:)` catches up).
    public func setHistoryEnabled(_ enabled: Bool, engineID: String, history: SearchHistoryStore) throws {
        try setHistoryEnabled(enabled, engineID: engineID)
        try history.setEnabled(enabled, engineID: engineID)
    }

    /// Adds the engine to the end of the fallback list, or takes it out.
    /// Order is kept; `setFallbackIDs` sets the whole list.
    public func setIncludedInFallbacks(_ included: Bool, engineID: String) throws {
        try edit { user, table in
            guard table.engine(id: engineID) != nil else { throw SearchStoreError.unknownEngine(engineID) }
            var ids = user.fallbackIDs ?? self.defaultFallbackIDs
            ids.removeAll { $0 == engineID }
            if included { ids.append(engineID) }
            user.fallbackIDs = ids
        }
    }

    /// Sets an engine's tile. nil for a part means "derived", even for a
    /// shipped default (use `setColor`, `setMonogram`, `setSymbolName` to
    /// change one part, or `resetPresentation` for the shipped tile); an invalid
    /// colour or an empty monogram is also stored as nil (see
    /// `EnginePresentation`). Check user input first with
    /// `EngineTileColor(hex:)` and `EnginePresentation.normalizedMonogram`.
    public func setPresentation(colorHex: String?, monogram: String?, symbolName: String?, engineID: String) throws {
        try modify(engineID: engineID) {
            $0.colorHex = colorHex
            $0.monogram = monogram
            $0.symbolName = symbolName
        }
    }

    /// Sets the tile colour alone. nil means "the shipped colour" for a
    /// shipped default and "derived" for a user-added engine; an invalid hex
    /// is treated as nil. The monogram and symbol are left as they are.
    public func setColor(_ colorHex: String?, engineID: String) throws {
        let shipped = defaults.first { $0.id == engineID }?.colorHex
        try modify(engineID: engineID) { $0.colorHex = colorHex.flatMap { EngineTileColor(hex: $0)?.hex } ?? shipped }
    }

    /// Sets the monogram alone; nil (or one that normalises to empty) means
    /// the shipped monogram, or derived for a user-added engine.
    public func setMonogram(_ monogram: String?, engineID: String) throws {
        let shipped = defaults.first { $0.id == engineID }?.monogram
        try modify(engineID: engineID) { $0.monogram = monogram.flatMap(EnginePresentation.normalizedMonogram) ?? shipped }
    }

    /// Sets the SF Symbol fallback alone; nil (or blank) means the shipped
    /// symbol, or derived for a user-added engine.
    public func setSymbolName(_ symbolName: String?, engineID: String) throws {
        let shipped = defaults.first { $0.id == engineID }?.symbolName
        let trimmed = symbolName?.trimmingCharacters(in: .whitespacesAndNewlines)
        try modify(engineID: engineID) { $0.symbolName = (trimmed?.isEmpty == false ? trimmed : nil) ?? shipped }
    }

    /// Puts the whole tile back: the shipped colour, monogram and symbol for
    /// a shipped default, derived ones for a user-added engine.
    public func resetPresentation(engineID: String) throws {
        let shipped = defaults.first { $0.id == engineID }
        try modify(engineID: engineID) {
            $0.colorHex = shipped?.colorHex
            $0.monogram = shipped?.monogram
            $0.symbolName = shipped?.symbolName
        }
    }

    /// Changes fields that cannot make an engine invalid, without the
    /// keyword and template checks of `update` (so a switch can be flipped
    /// on an engine whose keyword is currently shadowed).
    private func modify(engineID: String, _ change: @escaping (inout SearchEngine) -> Void) throws {
        try edit { user, table in
            guard var e = table.engine(id: engineID) else { throw SearchStoreError.unknownEngine(engineID) }
            change(&e)
            e = Self.normalized(e)
            if let i = user.custom.firstIndex(where: { $0.id == engineID }) {
                user.custom[i] = e
            } else if self.isDefault(id: engineID) {
                Self.setOverride(e, in: &user, defaults: self.defaults)
            } else if let i = user.overrides.firstIndex(where: { $0.id == engineID }) {
                // An override whose default no longer ships: kept whole.
                user.overrides[i].engine = e
            }
        }
    }
}
