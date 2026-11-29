import Foundation

// The seams of wave 6's held-text work (design/WAVE6.md, Stream B): what Instant Send holds, as
// other modules may see it, and the services it asks once when text is held. Every one of them is
// read at show time or on Return, never as work on the keystroke path.

/// What Instant Send holds right now (SPEC 20), for modules whose rows exist only while
/// something is held (prompt templates). Kept only while the launcher shows the subject.
public enum HeldSubject: Equatable, Sendable {
    /// Selected text, and the name of the app it came from when known.
    case text(String, app: String?)
    /// Files and folders, in the order picked up, and the app they were selected in (Finder).
    case files([AskAttachment], app: String?)

    public var isText: Bool { if case .text = self { return true } else { return false } }
}

/// Published by Instant Send (`registrar.provide(HeldSubjectSource.self, …)`). `holding` is a
/// stored value and an id comparison: cheap enough to read inside a keystroke.
@MainActor
public protocol HeldSubjectSource: AnyObject {
    /// What the launcher holds now; nil when it holds nothing.
    var holding: HeldSubject? { get }
}

/// An answer for held text such as "1,299 * 0.8" or "45 usd" (design/WAVE6.md "instant-calculate").
public struct CalcAnswer: Equatable, Sendable {
    /// As the calculator shows it, in the locale's format: "1,039.2", "3.106855961 mi", "41.40 EUR".
    public var display: String
    /// The bare number, for a spreadsheet: "1039.2".
    public var plain: String
    /// The expression as read ("1,299 * 0.8"; "45 usd in EUR" for an amount converted to the
    /// default currency).
    public var expression: String
    /// "Rates from Nov 26, 2026" when exchange rates older than a day went into the answer.
    public var ratesNote: String?

    public init(display: String, plain: String, expression: String, ratesNote: String? = nil) {
        self.display = display
        self.plain = plain
        self.expression = expression
        self.ratesNote = ratesNote
    }

    /// The expression with typeset operators ("1,299 × 0.8", "10 ÷ 4", "5 − 2"), as the row's
    /// line shows it and Copy Expression and Result copies it, so the two always agree. A minus
    /// is changed only between spaces, where it cannot be a sign or part of a date.
    public var prettyExpression: String {
        expression.replacingOccurrences(of: "*", with: "\u{00D7}")
            .replacingOccurrences(of: " / ", with: " \u{00F7} ")
            .replacingOccurrences(of: " - ", with: " \u{2212} ")
    }

    /// "1,299 × 0.8 = 1,039.2": what Copy Expression and Result copies.
    public var expressionAndResult: String { prettyExpression + " = " + display }
}

/// The calculator as a service, published by MonocleCalc. Asked once per hold of text (at
/// present time), never per keystroke. Currency uses cached rates only: it never starts a request.
@MainActor
public protocol CalcService: AnyObject {
    /// The answer for a held text, or nil: not maths, a lone number or amount with no
    /// conversion, longer than 200 characters, or the calculator switched off.
    func answer(forHeldText text: String) -> CalcAnswer?
}

/// The prompt templates (MonocleAI) as rows of the held subject's Tab list: one action per
/// template that takes what is held. Asked when that list is built.
@MainActor
public protocol PromptTemplateSource: AnyObject {
    func templateActions(for subject: HeldSubject) -> [Action]
}

/// A row's second line in an action list, worked out only when the row is drawn and then kept:
/// a text transform's result (design/WAVE6.md "text-actions") is not computed for rows that never
/// scroll into view. Created per list, so it lives no longer than the list.
@MainActor
public final class ActionDetail {
    private var make: (() -> String)?
    private var cached: String?

    public init(_ make: @escaping @MainActor () -> String) { self.make = make }
    public init(text: String) { cached = text }

    /// The text, computed the first time it is asked for.
    public var text: String {
        if let cached { return cached }
        let value = make?() ?? ""
        cached = value
        make = nil
        return value
    }
}
