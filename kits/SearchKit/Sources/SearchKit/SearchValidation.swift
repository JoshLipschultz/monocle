import Foundation

/// A problem with a user-entered engine. `field` says where to show it.
public struct SearchValidationIssue: Error, Sendable, Equatable {
    public enum Field: Sendable, Equatable {
        case id, keyword, name, urlTemplate, suggestionsTemplate
    }

    public enum Reason: Sendable, Equatable {
        case empty
        /// Another engine (its id) already uses this id or keyword.
        case duplicate(of: String)
        /// The keyword is one of the launcher's own prefixes.
        case reserved
        /// The keyword contains whitespace or control characters.
        case containsWhitespace
        /// Longer than `SearchValidation.maxKeywordLength` characters.
        case tooLong
        /// The keyword would be read as a web address ("a.com").
        case looksLikeURL
        /// The keyword contains a character that cannot be seen or typed: a
        /// format character (zero-width space or joiner, byte-order mark,
        /// bidi control, soft hyphen) or a combining mark with no base.
        case invisibleCharacters
        case template(SearchTemplateError)
    }

    public var field: Field
    public var reason: Reason

    public init(field: Field, reason: Reason) {
        self.field = field
        self.reason = reason
    }
}

public enum SearchValidation {
    public static let maxKeywordLength = 24

    /// Keywords the launcher keeps for itself. The app passes its real list;
    /// these are the prefixes named in the spec plus the obvious path ones.
    public static let defaultReservedKeywords: Set<String> = ["=", "/", "~", ">", "?"]

    /// The stored form of a keyword: trimmed and lowercased.
    public static func normalizedKeyword(_ keyword: String) -> String {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Checks one keyword against the rules and the other engines.
    /// `engineID` is the engine being edited, so it does not clash with itself.
    public static func validateKeyword(
        _ keyword: String,
        engineID: String?,
        others: [SearchEngine],
        reserved: Set<String> = defaultReservedKeywords
    ) -> [SearchValidationIssue.Reason] {
        let k = normalizedKeyword(keyword)
        if k.isEmpty { return [.empty] }
        var reasons: [SearchValidationIssue.Reason] = []
        if k.unicodeScalars.contains(where: {
            $0.properties.isWhitespace || $0.properties.generalCategory == .control
        }) {
            reasons.append(.containsWhitespace)
        }
        if hasInvisibleCharacters(k) { reasons.append(.invisibleCharacters) }
        if k.count > maxKeywordLength { reasons.append(.tooLong) }
        let reservedLower = Set(reserved.map { $0.lowercased() })
        // A reserved prefix character also rules out keywords starting with it
        // ("=x"), since the launcher routes on the first character.
        if reservedLower.contains(k)
            || reservedLower.contains(where: { $0.count == 1 && !($0.first!.isLetter || $0.first!.isNumber) && k.hasPrefix($0) }) {
            reasons.append(.reserved)
        }
        if reasons.isEmpty, URLDetector.detect(k) != nil { reasons.append(.looksLikeURL) }
        if let clash = others.first(where: { $0.id != engineID && normalizedKeyword($0.keyword) == k }) {
            reasons.append(.duplicate(of: clash.id))
        }
        return reasons
    }

    /// True for a format character (general category Cf: U+200B-U+200F,
    /// U+202A-U+202E, U+2060, U+FEFF, U+00AD …) anywhere, or a combining
    /// mark at the start. Variation selectors are left alone, so a plain
    /// emoji keyword is fine; an emoji sequence joined with U+200D is not.
    static func hasInvisibleCharacters(_ keyword: String) -> Bool {
        if let first = keyword.unicodeScalars.first {
            switch first.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: return true
            default: break
            }
        }
        return keyword.unicodeScalars.contains { $0.properties.generalCategory == .format }
    }

    /// Checks a whole engine against the rest of the table. An empty result
    /// means it can be saved.
    public static func validate(
        _ engine: SearchEngine,
        others: [SearchEngine],
        reserved: Set<String> = defaultReservedKeywords
    ) -> [SearchValidationIssue] {
        var issues: [SearchValidationIssue] = []
        if engine.id.isEmpty {
            issues.append(.init(field: .id, reason: .empty))
        }
        if engine.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append(.init(field: .name, reason: .empty))
        }
        for reason in validateKeyword(engine.keyword, engineID: engine.id, others: others, reserved: reserved) {
            issues.append(.init(field: .keyword, reason: reason))
        }
        do { _ = try SearchTemplate(engine.urlTemplate) } catch {
            issues.append(.init(field: .urlTemplate, reason: .template(error)))
        }
        if let suggestions = engine.suggestionsTemplate {
            do { _ = try SearchTemplate(suggestions) } catch {
                issues.append(.init(field: .suggestionsTemplate, reason: .template(error)))
            }
        }
        return issues
    }
}
