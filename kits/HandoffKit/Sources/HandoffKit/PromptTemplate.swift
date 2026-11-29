import Foundation

/// A ready-made prompt for held text or files (design/WAVE6.md "prompt-templates"): "Summarise",
/// "Explain This Error". Filled by `fill(_:text:app:language:)` and handed to the assistant by the
/// app's existing routes. Plain data: the app stores the list in its settings.
public struct PromptTemplate: Codable, Equatable, Sendable {
    /// What a template can be used on.
    public enum Takes: String, Codable, CaseIterable, Sendable {
        case text, files, both

        public var acceptsText: Bool { self != .files }
        public var acceptsFiles: Bool { self != .text }
    }

    /// The row's name ("Summarise"); may contain `{lang}` ("Translate to {lang}").
    public var name: String
    /// The prompt, with `{text}`, `{app}` and `{lang}` placeholders.
    public var template: String
    public var takes: Takes
    public var assistant: HandoffApp

    public init(name: String, template: String, takes: Takes, assistant: HandoffApp = .claude) {
        self.name = name
        self.template = template
        self.takes = takes
        self.assistant = assistant
    }

    /// The six built-in templates. Each can be edited or deleted; Restore Defaults brings these back.
    public static let defaults: [PromptTemplate] = [
        PromptTemplate(name: "Summarise", template: "Summarise in 5 short bullets:\n\n{text}", takes: .both),
        PromptTemplate(name: "Explain", template: "Explain this simply:\n\n{text}", takes: .text),
        PromptTemplate(name: "Explain This Error", template: "Explain this error and how to fix it:\n\n{text}", takes: .text),
        PromptTemplate(name: "Fix Grammar",
                       template: "Fix the grammar and spelling, keep my tone, reply with only the text:\n\n{text}", takes: .text),
        PromptTemplate(name: "Translate to {lang}", template: "Translate into {lang}:\n\n{text}", takes: .text),
        PromptTemplate(name: "Review This Code", template: "Review this code for bugs:\n\n{text}", takes: .both),
    ]

    /// The prompt with its placeholders filled. `text` nil means files ride along instead: `{text}`
    /// and the blank lines and spaces before it are removed. `{app}` is the app the text came from
    /// ("" when unknown), `{lang}` the translation language. Any other `{word}` stays as written,
    /// so a brace in a prompt about code is never eaten. A template without `{text}` ("Summarise
    /// this", typed in Settings) gets the text after a blank line: Return never sends the
    /// instruction without the selection it was for.
    public static func fill(_ template: String, text: String?, app: String? = nil, language: String = "English") -> String {
        // {app} and {lang} first and {text} last, so braces inside the held text are never touched.
        var out = template.replacingOccurrences(of: "{app}", with: app ?? "").replacingOccurrences(of: "{lang}", with: language)
        if let text {
            if out.contains("{text}") {
                out = out.replacingOccurrences(of: "{text}", with: text)
            } else {
                out += "\n\n" + text
            }
        } else {
            while let range = out.range(of: "{text}") {
                var start = range.lowerBound
                while start > out.startIndex, out[out.index(before: start)].isWhitespace { start = out.index(before: start) }
                out.removeSubrange(start..<range.upperBound)
            }
        }
        return out
    }

    /// The row's name with `{lang}` filled ("Translate to French").
    public func displayName(language: String) -> String {
        name.replacingOccurrences(of: "{lang}", with: language)
    }

    /// The language a `{lang}` placeholder means: `setting` when it has text, otherwise the
    /// Mac's own language, named in English ("French"), as the prompt is written in English.
    public static func language(setting: String, locale: Locale = .current) -> String {
        let trimmed = setting.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let code = locale.language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en_US").localizedString(forLanguageCode: code) ?? "English"
    }
}

/// Stored by its raw value ("claude", "gemini") in a template.
extension HandoffApp: Codable {}
