import Foundation

/// One keyword a provider declares, as the Keywords table shows it.
public struct KeywordEntry: Equatable, Sendable, Identifiable {
    public var provider: ProviderID
    /// What the keyword does, from `ProviderKeyword.title` ("Calculate", "Search eBay"); the
    /// provider's id when the keyword has no title.
    public var title: String
    /// The prefix when nobody has changed it.
    public var defaultPrefix: String
    /// The prefix typed now; nil while the keyword is switched off.
    public var currentPrefix: String?
    public var exclusive: Bool
    public var requiresSpace: Bool
    /// The keyword opens a search scope (SPEC 16).
    public var opensScope: Bool
    /// The provider stores this keyword itself (a search engine's lives in the engine table):
    /// a change goes to it (`KeywordEditingProvider`), not to `Settings.keywordOverrides`.
    public var isManagedByProvider: Bool
    /// The keyword exactly as the provider declares it now.
    public var declared: ProviderKeyword
    /// The table may change it. False for the launcher's reserved prefixes (`~/` and `/`, which
    /// Browse Into writes into the field itself).
    public var isEditable: Bool

    /// Stable for one declared keyword: the provider and the declared prefix.
    public var id: String { provider.rawValue + " " + declared.prefix.lowercased() }
    public var isEnabled: Bool { currentPrefix != nil }
    /// Renamed or switched off.
    public var isChanged: Bool {
        guard let currentPrefix else { return true }
        return currentPrefix.caseInsensitiveCompare(defaultPrefix) != .orderedSame
    }
}

/// Why a proposed keyword is refused, with the sentence the Keywords table shows.
public enum KeywordProblem: Equatable, Sendable, CustomStringConvertible {
    case empty
    case containsWhitespace
    case tooLong(limit: Int)
    /// One of the launcher's own prefixes (`KeywordCatalog.reserved`), which it means.
    case reserved(prefix: String, use: String)
    /// Typing one would also type the other: the same prefix, or a prefix that does not need a
    /// space and starts the other one ("c" and "clip", "=" and "=x").
    case clash(prefix: String, other: String, title: String, relation: Relation)
    /// The provider that keeps the keyword refused it, in its own words.
    case refused(String)
    /// One of the launcher's reserved prefixes, which cannot be renamed or switched off.
    case fixed(prefix: String, use: String)

    public enum Relation: Equatable, Sendable {
        /// The same prefix.
        case same
        /// The proposed prefix starts the other one, so it would take its texts.
        case hides
        /// The other prefix starts the proposed one.
        case startsWith
    }

    public var message: String {
        switch self {
        case .empty: return "Type a keyword."
        case .containsWhitespace: return "A keyword can’t contain spaces."
        case .tooLong(let limit): return "A keyword can be at most \(limit) characters long."
        case .reserved(let prefix, let use): return "“\(prefix)” is reserved for \(use)."
        case .clash(let prefix, let other, let title, let relation):
            switch relation {
            case .same: return "“\(prefix)” is already used by \(title)."
            case .hides: return "“\(prefix)” would hide “\(other)”, used by \(title)."
            case .startsWith: return "“\(prefix)” starts with “\(other)”, used by \(title)."
            }
        case .refused(let why): return why
        case .fixed(let prefix, let use): return "“\(prefix)” is used for \(use) and can’t be changed."
        }
    }

    public var description: String { message }
}

/// Why a proposed abbreviation is refused (`KeywordCatalog.validateAbbreviation`), with the
/// sentence the action list's notice and the Keywords page show.
public enum AbbreviationProblem: Equatable, Sendable, CustomStringConvertible {
    case empty
    case containsWhitespace
    case tooLong(limit: Int)
    case reserved(prefix: String, use: String)
    /// It is a keyword that is on ("w", Wikipedia's).
    case keyword(prefix: String, owner: String)
    /// A keyword that needs no space starts it ("=x" and "=").
    case startsWithKeyword(text: String, prefix: String, owner: String)
    /// Another item has it.
    case taken(text: String, title: String)
    /// The calculator reads it as a sum ("1+1", "2e3"): its inline answer would have to give way.
    case calculation(text: String)
    /// No abbreviation store (a catalog of keywords only).
    case unavailable

    public var message: String {
        switch self {
        case .empty: return "Type an abbreviation"
        case .containsWhitespace: return "An abbreviation can\u{2019}t contain spaces"
        case .tooLong(let limit): return "An abbreviation can be at most \(limit) characters long"
        case .reserved(let prefix, let use): return "\u{201C}\(prefix)\u{201D} is reserved for \(use)"
        case .keyword(let prefix, let owner): return "\u{201C}\(prefix)\u{201D} is \(owner)\u{2019}s keyword"
        case .startsWithKeyword(let text, let prefix, let owner):
            return "\u{201C}\(text)\u{201D} starts with \u{201C}\(prefix)\u{201D}, \(owner)\u{2019}s keyword"
        case .taken(let text, let title): return "\u{201C}\(text)\u{201D} already opens \(title)"
        case .calculation(let text): return "\u{201C}\(text)\u{201D} is a calculation"
        case .unavailable: return "Abbreviations can\u{2019}t be changed here"
        }
    }

    public var description: String { message }
}

/// A provider that keeps some of its keywords in its own store (MonocleWebSearch: an engine's
/// keyword is a column of the engine table) instead of letting `Settings.keywordOverrides`
/// rename them. `KeywordCatalog` hands such a keyword's changes to the provider, which stores
/// them, declares the new prefix and calls `host.keywordsDidChange`.
@MainActor
public protocol KeywordEditingProvider: Provider {
    /// True for a declared keyword this provider stores itself.
    func managesKeyword(_ keyword: ProviderKeyword) -> Bool
    /// What the keyword is when nobody has changed it (the shipped table's value).
    func defaultPrefix(of keyword: ProviderKeyword) -> String
    /// Renames the keyword to `prefix`, or switches it off (nil). Returns why it was refused, in
    /// plain words, or nil when it was done. Called only with a prefix the catalog accepted.
    func setKeyword(_ keyword: ProviderKeyword, to prefix: String?) -> String?
}

/// Every keyword the registered providers declare, with the user's changes, in one list, and
/// the one place that changes them (SPEC 16, the Keywords table of the Index & Keywords window).
///
/// A change is checked first (`validate`): not empty, no spaces, not over 24 characters, not
/// one of the launcher's reserved prefixes, and no clash with any other keyword that is on.
/// Then it is written to `Settings.keywordOverrides` (or handed to the provider that keeps the
/// keyword, `KeywordEditingProvider`); the pipeline made by `ModuleRegistrar.makePipeline`
/// follows the settings, so the next keystroke routes by the new keyword. Get it from
/// `ModuleRegistrar.keywordCatalog`.
@MainActor
public final class KeywordCatalog {
    public static let maximumLength = 24
    /// Prefixes the launcher itself means, with what for. They are reserved even while their
    /// provider does not declare them (`~/` and `/` exist only while file search is on).
    public static let standardReserved: [String: String] = Dictionary(
        uniqueKeysWithValues: BrowseQuery.keywords.map { ($0.prefix, "browsing folders") })

    public let settings: SettingsStore
    public let reserved: [String: String]
    /// The hand-assigned abbreviations (SPEC 24), checked against the keywords both ways; nil
    /// for a catalog of keywords only.
    public let abbreviations: AbbreviationStore?
    /// The calculator's word for "this is maths" (`MathsDetecting`), asked only when an
    /// abbreviation is assigned. An abbreviation pins above a learned pick, which already ranks
    /// above an inline answer; so text that is a sum is refused, and answers keep winning.
    public var readsAsMaths: (@MainActor (String) -> Bool)?
    private let providers: () -> [any Provider]

    public init(providers: @escaping () -> [any Provider], settings: SettingsStore,
                reserved: [String: String] = KeywordCatalog.standardReserved, abbreviations: AbbreviationStore? = nil) {
        self.providers = providers
        self.settings = settings
        self.reserved = reserved
        self.abbreviations = abbreviations
    }

    /// Every declared keyword with a prefix, by provider in registration order, then as each
    /// provider lists them. A keyword switched off is listed with `currentPrefix` nil.
    public var entries: [KeywordEntry] {
        let overrides = settings.settings.keywordOverrides
        var out: [KeywordEntry] = []
        for p in providers() {
            let editor = p as? any KeywordEditingProvider
            var seen = Set<String>()
            for k in p.keywords where !k.prefix.isEmpty && seen.insert(k.prefix.lowercased()).inserted {
                let managed = editor?.managesKeyword(k) ?? false
                let current: String?
                let defaultPrefix: String
                if managed, let editor {
                    current = k.prefix
                    defaultPrefix = editor.defaultPrefix(of: k)
                } else {
                    defaultPrefix = k.prefix
                    switch KeywordOverride.change(for: p.id, prefix: k.prefix, in: overrides) {
                    case nil: current = k.prefix
                    case .rename(let r)?: current = r
                    case .disable?: current = nil
                    }
                }
                out.append(KeywordEntry(provider: p.id, title: k.title.isEmpty ? p.id.rawValue : k.title,
                                        defaultPrefix: defaultPrefix, currentPrefix: current, exclusive: k.exclusive,
                                        requiresSpace: k.requiresSpace, opensScope: k.scope != nil,
                                        isManagedByProvider: managed, declared: k,
                                        isEditable: reserved[k.prefix] == nil))
            }
        }
        return out
    }

    /// The entry for a provider's keyword by its declared prefix.
    public func entry(provider: ProviderID, keyword: String) -> KeywordEntry? {
        entries.first { $0.provider == provider && $0.declared.prefix.caseInsensitiveCompare(keyword) == .orderedSame }
    }

    /// What `prefix` becomes when stored: leading and trailing spaces dropped.
    public static func normalized(_ prefix: String) -> String { prefix.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Why `prefix` cannot be the keyword of `entry`, or nil when it can. Checked against every
    /// other keyword that is on (as the user spells it) and the reserved prefixes. A reserved
    /// keyword itself cannot be changed at all.
    public func validate(_ prefix: String, for entry: KeywordEntry) -> KeywordProblem? {
        let p = KeywordCatalog.normalized(prefix)
        if let fixed = fixedProblem(entry) {
            return p.caseInsensitiveCompare(entry.declared.prefix) == .orderedSame ? nil : fixed
        }
        guard !p.isEmpty else { return .empty }
        guard !p.contains(where: { $0.isWhitespace }) else { return .containsWhitespace }
        guard p.count <= KeywordCatalog.maximumLength else { return .tooLong(limit: KeywordCatalog.maximumLength) }
        for (r, use) in reserved.sorted(by: { $0.key < $1.key })
        where KeywordCatalog.relation(p, entry.requiresSpace, r, false) != nil {
            return .reserved(prefix: r, use: use)
        }
        for other in entries where other.id != entry.id {
            guard let theirs = other.currentPrefix,
                  let relation = KeywordCatalog.relation(p, entry.requiresSpace, theirs, other.requiresSpace) else { continue }
            return .clash(prefix: p, other: theirs, title: other.title, relation: relation)
        }
        return abbreviationClash(p, for: entry)
    }

    /// An abbreviation is the whole text, as a keyword with nothing after it would be typed: a
    /// keyword the same as one, or one that takes no space and starts one, is refused.
    private func abbreviationClash(_ prefix: String, for entry: KeywordEntry) -> KeywordProblem? {
        for a in abbreviations?.entries ?? [] {
            if let relation = KeywordCatalog.relation(AbbreviationStore.fold(prefix), entry.requiresSpace, AbbreviationStore.fold(a.text), true) {
                return .clash(prefix: prefix, other: a.text, title: a.title, relation: relation)
            }
        }
        return nil
    }

    // MARK: Abbreviations (SPEC 24)

    /// Why `text` cannot be the abbreviation of `itemID`, or nil when it can: 1 to 12
    /// characters with no spaces, not a keyword that is on, nor started by one that takes no
    /// space ("=x"), nor one of the launcher's reserved prefixes, nor another item's abbreviation.
    /// Compared folded, as the matcher compares.
    public func validateAbbreviation(_ text: String, for itemID: ItemID) -> AbbreviationProblem? {
        let shown = KeywordCatalog.normalized(text)
        let folded = AbbreviationStore.fold(shown)
        guard !folded.isEmpty else { return .empty }
        guard !shown.contains(where: { $0.isWhitespace }) else { return .containsWhitespace }
        guard shown.count <= AbbreviationStore.maximumLength else { return .tooLong(limit: AbbreviationStore.maximumLength) }
        for (r, use) in reserved.sorted(by: { $0.key < $1.key }) where folded.hasPrefix(r.lowercased()) {
            return .reserved(prefix: r, use: use)
        }
        for entry in entries {
            guard let theirs = entry.currentPrefix else { continue }
            let key = AbbreviationStore.fold(theirs)
            let owner = entry.declared.scope?.title ?? entry.title
            if key == folded { return .keyword(prefix: theirs, owner: owner) }
            if !entry.requiresSpace, folded.hasPrefix(key) { return .startsWithKeyword(text: shown, prefix: theirs, owner: owner) }
        }
        if let taken = abbreviations?.abbreviation(text: folded), taken.itemID != itemID {
            return .taken(text: taken.text, title: taken.title)
        }
        if readsAsMaths?(shown) ?? false { return .calculation(text: shown) }
        return nil
    }

    /// Gives `item` the abbreviation `text`, or says why not and changes nothing.
    @discardableResult
    public func assignAbbreviation(_ text: String, to item: Item) -> AbbreviationProblem? {
        guard let abbreviations else { return .unavailable }
        if let problem = validateAbbreviation(text, for: item.id) { return problem }
        abbreviations.set(KeywordCatalog.normalized(text), for: item)
        return nil
    }

    /// Changes an existing abbreviation's text (the Keywords page), or says why not.
    @discardableResult
    public func renameAbbreviation(of itemID: ItemID, to text: String) -> AbbreviationProblem? {
        guard let abbreviations, abbreviations.abbreviation(for: itemID) != nil else { return .unavailable }
        if let problem = validateAbbreviation(text, for: itemID) { return problem }
        abbreviations.rename(itemID, to: KeywordCatalog.normalized(text))
        return nil
    }

    /// How two keywords overlap, or nil when no text starts with both. A keyword that needs a
    /// space overlaps another that needs one only when the two are the same; one that needs no
    /// space overlaps every keyword it starts.
    static func relation(_ a: String, _ aSpace: Bool, _ b: String, _ bSpace: Bool) -> KeywordProblem.Relation? {
        let la = a.lowercased(), lb = b.lowercased()
        if la == lb { return .same }
        if !aSpace, lb.hasPrefix(la) { return .hides }
        if !bSpace, la.hasPrefix(lb) { return .startsWith }
        return nil
    }

    /// Makes `prefix` the keyword of `entry` (the default prefix puts it back as declared).
    /// Returns the problem and changes nothing when it is refused.
    /// Refuses any change to a reserved keyword.
    private func fixedProblem(_ entry: KeywordEntry) -> KeywordProblem? {
        reserved[entry.declared.prefix].map { .fixed(prefix: entry.declared.prefix, use: $0) }
    }

    @discardableResult
    public func setPrefix(_ prefix: String, for entry: KeywordEntry) -> KeywordProblem? {
        if let fixed = fixedProblem(entry) { return fixed }
        let p = KeywordCatalog.normalized(prefix)
        if let problem = validate(p, for: entry) { return problem }
        if entry.isManagedByProvider { return handToProvider(entry, p) }
        // Keywords are matched without regard to case, so "CLIP" is the default "clip".
        store(entry, p.caseInsensitiveCompare(entry.defaultPrefix) == .orderedSame ? nil : .rename(p))
        return nil
    }

    /// Switches a keyword off, or on again with the prefix it had before it was switched off
    /// (its default). Switching on is refused if another keyword took that prefix meanwhile.
    @discardableResult
    public func setEnabled(_ enabled: Bool, for entry: KeywordEntry) -> KeywordProblem? {
        if let fixed = fixedProblem(entry) { return enabled ? nil : fixed }
        if entry.isManagedByProvider {
            return enabled ? handToProvider(entry, entry.currentPrefix ?? entry.defaultPrefix) : handToProvider(entry, nil)
        }
        guard enabled else {
            store(entry, .disable)
            return nil
        }
        guard !entry.isEnabled else { return nil }
        if let problem = validate(entry.defaultPrefix, for: entry) { return problem }
        store(entry, nil)
        return nil
    }

    /// The keyword as its provider declares it.
    @discardableResult
    public func restoreDefault(for entry: KeywordEntry) -> KeywordProblem? {
        if entry.isManagedByProvider { return setPrefix(entry.defaultPrefix, for: entry) }
        if let problem = validate(entry.defaultPrefix, for: entry) { return problem }
        store(entry, nil)
        return nil
    }

    /// Every keyword kept in settings as its provider declares it. (Keywords a provider keeps
    /// itself are its own to restore: the engine table has its own Restore Defaults.) A keyword
    /// whose default another took meanwhile (a search engine given "quit" after Quit was renamed)
    /// keeps its change, so neither loses its keyword; those are returned with why.
    @discardableResult
    public func restoreAllDefaults() -> [(entry: KeywordEntry, problem: KeywordProblem)] {
        let all = entries
        let restoring = all.filter { !$0.isManagedByProvider && $0.isChanged && $0.isEditable }
        let restoringIDs = Set(restoring.map(\.id))
        var kept: [(entry: KeywordEntry, problem: KeywordProblem)] = []
        var keptIDs: Set<String> = []
        // Only what stays as it is can be in the way (the others go back to their defaults,
        // which never clash with one another as declared). A keyword kept on its change stays
        // too, so it is checked against again until nothing more is kept.
        var changed = true
        while changed {
            changed = false
            for entry in restoring where !keptIDs.contains(entry.id) {
                for other in all where other.id != entry.id && (!restoringIDs.contains(other.id) || keptIDs.contains(other.id)) {
                    guard let theirs = other.currentPrefix,
                          let relation = KeywordCatalog.relation(entry.defaultPrefix, entry.requiresSpace, theirs, other.requiresSpace)
                    else { continue }
                    kept.append((entry, .clash(prefix: entry.defaultPrefix, other: theirs, title: other.title, relation: relation)))
                    keptIDs.insert(entry.id)
                    changed = true
                    break
                }
            }
        }
        settings.update { s in
            s.keywordOverrides.removeAll { o in
                !all.contains { $0.provider == o.provider && keptIDs.contains($0.id)
                    && $0.declared.prefix.caseInsensitiveCompare(o.keyword) == .orderedSame }
            }
        }
        return kept
    }

    private func handToProvider(_ entry: KeywordEntry, _ prefix: String?) -> KeywordProblem? {
        guard let editor = providers().first(where: { $0.id == entry.provider }) as? any KeywordEditingProvider else {
            return .refused("This keyword can’t be changed here.")
        }
        return editor.setKeyword(entry.declared, to: prefix).map(KeywordProblem.refused)
    }

    private func store(_ entry: KeywordEntry, _ change: KeywordOverride.Change?) {
        settings.update { s in
            s.keywordOverrides.removeAll {
                $0.provider == entry.provider && $0.keyword.caseInsensitiveCompare(entry.declared.prefix) == .orderedSame
            }
            if let change { s.keywordOverrides.append(KeywordOverride(provider: entry.provider, keyword: entry.declared.prefix,
                                                                      change: change)) }
        }
    }
}
