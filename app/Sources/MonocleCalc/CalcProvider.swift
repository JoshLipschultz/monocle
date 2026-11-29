import Foundation
import MonocleCore
import CalcKit

/// The quick-maths provider: at most one row, the answer, in the same frame as the keystroke.
///
/// **When a row shows.** Plain text ("2+2", "5 km in miles") shows an answer when CalcKit's
/// detector says it is maths, the evaluation has a value and something was actually computed:
/// a bare number or quantity ("42", "5 km", "2+") is hidden, so ordinary typing never grows a
/// row, and so is a number with a half-typed exponent ("1e", "2e", "1e+", "1e-": scientific
/// notation on its way, which CalcKit gives no answer for) and a percentage of nothing yet
/// ("50% off"). After the "=" keyword the row shows whenever there is a value ("=42", "=pi"). Anything
/// that cannot be evaluated, half-typed or wrong, shows nothing: there is no error row.
///
/// **The row.** Title: the formatted result ("1,234.5", "3.106855961 mi", "92.35 EUR").
/// Subtitle: the expression as read (see `normalised`); when an exchange rate went into the
/// answer, also the day the rates are from ("100 usd in eur · Rates from Nov 27, 2026"), since
/// they are daily reference rates and may be a few days old. Payload: `.text` with the plain number
/// ("1234.5"), which is what Copy Number copies. The id is always "calc:answer": there is one
/// answer row, and nothing about a single sum is worth remembering by id.
///
/// **Cost per keystroke** (`CalcBenchmarkTests`, Apple Silicon, macOS 27.2, release build, median
/// of 200 batches of 100 calls of `query(_:into:)`, two runs; a debug build is 3 to 12 times slower):
///
/// | Typed | Time |
/// |---|---|
/// | "safari" (not maths: the detector rejects it) | about 0.06 µs |
/// | "2+2" | about 1.7 µs |
/// | "1,234.5 * 3 + 20%" | about 5.4 µs |
/// | "5 km in miles" | about 6.6 µs |
/// | "100 usd in eur", with a test rate source of 171 currencies | about 26 µs |
/// | typing "100 usd in eur" through a `QueryPipeline` holding only this provider | about 12 µs per key |
///
/// A text that is not maths costs the detector alone. A maths text adds one evaluation, the
/// row's strings, and, only when the text has a word that may be a currency code, one read of
/// the rate source's currency list (most of the 26 µs: the test source sorts its 171 codes on
/// every read, and a set is built from them). All of it is two to three orders of magnitude
/// under the 4 ms keystroke budget, so nothing is cached between keystrokes.
@MainActor
final class CalcProvider: Provider, MathsDetecting, CalcService {
    static let providerID: ProviderID = "calc"
    static let answerID = ItemID(provider: providerID, key: "answer")
    static let keyword = ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")
    /// CalcKit reads at most this many characters; longer text is never maths.
    static let maxLength = 256

    let id = CalcProvider.providerID
    var keywords: [ProviderKeyword] { isEnabled ? [CalcProvider.keyword] : [] }

    let format: NumberFormat
    /// For the date in a currency answer's subtitle.
    let locale: Locale
    /// The currency an amount held on its own ("45 usd") is converted to: the region's.
    let defaultCurrency: String?
    private let rateSource: @MainActor () -> (any CurrencyRateSource)?
    /// The last rates day written out, so typing on does not format the same date again.
    private var ratesNote: (date: Date, text: String)?
    private(set) var isEnabled = true
    private weak var host: (any ProviderHost)?
    /// The row of the latest answer, for `item(for:)`.
    private var lastAnswer: Item?

    init(format: NumberFormat, locale: Locale = .current, defaultCurrency: String? = nil,
         rateSource: @escaping @MainActor () -> (any CurrencyRateSource)? = { nil }) {
        self.format = format
        self.locale = locale
        self.defaultCurrency = defaultCurrency ?? locale.currency?.identifier
        self.rateSource = rateSource
    }

    func start(host: any ProviderHost) {
        self.host = host
        setEnabled(CalcModule.Options.current(host.settings).enabled)
    }

    func stop() { lastAnswer = nil }

    /// Turning the provider off also gives the "=" keyword back.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { lastAnswer = nil }
        host?.keywordsDidChange(id)
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        guard let item = answer(for: query) else { return }
        lastAnswer = item
        results.append(Candidate(item: item,
                                 score: ScoreScale.prefixMatch(queryLength: min(query.text.utf8.count, 64)),
                                 pin: PinLevel.answer))
    }

    func item(for id: ItemID) -> Item? { id == CalcProvider.answerID ? lastAnswer : nil }

    /// `MathsDetecting`, for the web searches: the text is the calculator's, with or without
    /// an answer yet. CalcKit's own detector, the gate `answer(for:)` starts with.
    func readsAsMaths(_ text: String) -> Bool {
        isEnabled && !text.isEmpty && text.utf8.count <= CalcProvider.maxLength && Calculator.looksLikeMath(text)
    }

    /// The answer row for a query, or nil when there is nothing to show.
    func answer(for query: Query) -> Item? {
        guard isEnabled else { return nil }
        let text = query.text
        guard !text.isEmpty, text.utf8.count <= CalcProvider.maxLength else { return nil }
        let forced = query.keyword != nil
        // The cheap gate first: for ordinary typing this is the whole cost.
        guard forced || Calculator.looksLikeMath(text) else { return nil }
        guard forced || !CalcProvider.endsInHalfTypedExponent(text) else { return nil }
        guard let (result, ratesDate) = evaluated(text, forced: forced), forced || !result.isTrivial else { return nil }
        var subtitle = CalcProvider.normalised(text)
        if let ratesDate { subtitle += " · " + note(forRatesOf: ratesDate) }
        return Item(id: CalcProvider.answerID, kind: .calculation, title: result.display,
                    subtitle: subtitle, icon: .symbol("equal.square"),
                    payload: .text(result.plain))
    }

    /// CalcKit's value for `text`. `forced` restores the "=" the router removed, which is what
    /// tells the kit to answer "pi" or "e" on their own.
    func evaluate(_ text: String, forced: Bool) -> CalcResult? { evaluated(text, forced: forced)?.result }

    /// The value, and the day of the exchange rates when one went into it (nil otherwise).
    private func evaluated(_ text: String, forced: Bool) -> (result: CalcResult, ratesDate: Date?)? {
        let source = rateSource()
        let rates = source.map { RateBridge(source: $0) }
        guard let result = Calculator(format: format, rates: rates).evaluate(forced ? "=" + text : text) else { return nil }
        return (result, rates?.suppliedRate == true ? source?.ratesDate : nil)
    }

    /// "Rates from Nov 27, 2026" (the wording of the Currency settings page). The source gives the rates' day as a moment within that day in
    /// UTC, so the day is written out in UTC, whatever the time zone here.
    private func note(forRatesOf date: Date) -> String {
        if let ratesNote, ratesNote.date == date { return ratesNote.text }
        let text = CalcProvider.ratesNote(date, locale: locale)
        ratesNote = (date, text)
        return text
    }

    static func ratesNote(_ date: Date, locale: Locale) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.locale = locale
        style.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return "Rates from " + date.formatted(style)
    }

    /// A digit, "e" and a sign at the very end ("1e+", "2.5E-", "3*1e−"): the start of scientific
    /// notation, on its way to "1e-3". CalcKit leaves such a number out and answers with the rest
    /// of the input, if any ("(2+3)*1e-" is 5, partial); here the whole row is held back until
    /// the exponent has a digit, so the list does not show an answer and take it away again.
    /// The same text without the sign ("1e", "2e") needs nothing here: the kit has no answer for it.
    static func endsInHalfTypedExponent(_ text: String) -> Bool {
        var tail = text.unicodeScalars.reversed().lazy.filter { !$0.properties.isWhitespace }.makeIterator()
        guard let sign = tail.next(), sign == "+" || sign == "-" || sign == "\u{2212}",
              let e = tail.next(), e == "e" || e == "E",
              let digit = tail.next() else { return false }
        return ("0"..."9").contains(digit) || digit == "."
    }

    // MARK: Held text (design/WAVE6.md "instant-calculate")

    /// Held text longer than this is never read as a calculation: a selection that long is prose.
    static let heldTextLimit = 200
    /// Rates older than this are dated in a held answer's subtitle.
    static let staleRatesAge: TimeInterval = 24 * 3600

    /// `CalcService`: the answer for text selected in another app, asked once when it is held.
    /// The same gates as a typed query (maths only, nothing trivial, nothing half-typed), plus
    /// one thing a typed query has no use for: an amount on its own ("45 usd") is converted into
    /// the default currency, so holding a price shows what it costs here. Cached rates only.
    func answer(forHeldText raw: String) -> CalcAnswer? {
        // A long selection (a whole document) is turned away before the trim walks all of it:
        // generous room for surrounding whitespace, then the exact count below.
        guard isEnabled, raw.utf16.count <= CalcProvider.heldTextLimit * 4 else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= CalcProvider.heldTextLimit, !CalcProvider.isNotASumWhenSelected(text),
              Calculator.looksLikeMath(text), !CalcProvider.endsInHalfTypedExponent(text) else { return nil }
        guard var (result, ratesDate) = evaluated(text, forced: false), !result.isPartial else { return nil }
        var expression = CalcProvider.normalised(text)
        if result.isTrivial {
            // A lone number or quantity is not an answer; a lone amount is, once it is converted.
            guard let target = defaultCurrency, let converted = evaluated(text + " in " + target, forced: false),
                  converted.ratesDate != nil, !converted.result.isTrivial, !converted.result.isPartial else { return nil }
            (result, ratesDate) = converted
            expression += " in " + target
        }
        var note: String?
        if let ratesDate, let now = host?.clock.now(), now.timeIntervalSince(ratesDate) > CalcProvider.staleRatesAge {
            note = self.note(forRatesOf: ratesDate)
        }
        return CalcAnswer(display: result.display, plain: result.plain, expression: expression, ratesNote: note)
    }

    /// Text that reads as maths when typed on purpose but is something else when found selected
    /// in a page: numbers joined by hyphens or slashes with no spaces, which in a page are dates,
    /// phone numbers and ranges far more often than sums ("2026-11-29", "555-1234", "1/2/2026",
    /// and so also "10/4" and "100-20"), or a percentage alone ("12%"). A held "10 - 3", "10 / 4"
    /// or "1,299*0.8" is still a sum.
    static func isNotASumWhenSelected(_ text: String) -> Bool {
        let digitsAndSeparators = text.allSatisfy { $0.isNumber || $0 == "-" || $0 == "/" || $0 == "." }
        if digitsAndSeparators, text.contains(where: { $0 == "-" || $0 == "/" }) { return true }
        return text.hasSuffix("%") && text.dropLast().allSatisfy { $0.isNumber || $0 == "." || $0 == "," }
    }

    /// Whether `text` can be typed back in and read as a value (used before putting a result
    /// in the search field).
    func canRead(_ text: String) -> Bool { evaluate(text, forced: true) != nil }

    /// The expression as read: without the forcing "=" in front and the ignored "=" at the end,
    /// and with every run of whitespace as one space. The characters typed are otherwise kept,
    /// so the subtitle never claims a reading the calculator did not make.
    static func normalised(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in text.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !out.isEmpty
                continue
            }
            if out.isEmpty, scalar == "=" { continue }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.append(scalar)
        }
        while let last = out.last, last == "=" || last == " " { out.removeLast() }
        return String(out)
    }
}
