import Foundation
import MonocleCore
import CalcKit

/// The quick-maths provider: at most one row, the answer, in the same frame as the keystroke.
///
/// **When a row shows.** Plain text ("2+2", "5 km in miles") shows an answer when CalcKit's
/// detector says it is maths, the evaluation has a value and something was actually computed:
/// a bare number or quantity ("42", "5 km", "2+") is hidden, so ordinary typing never grows a
/// row. After the "=" keyword the row shows whenever there is a value ("=42", "=pi"). Anything
/// that cannot be evaluated, half-typed or wrong, shows nothing: there is no error row.
///
/// **The row.** Title: the formatted result ("1,234.5", "3.106855961 mi", "92.35 EUR").
/// Subtitle: the expression as read (see `normalised`). Payload: `.text` with the plain number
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
final class CalcProvider: Provider {
    static let providerID: ProviderID = "calc"
    static let answerID = ItemID(provider: providerID, key: "answer")
    static let keyword = ProviderKeyword(prefix: "=", requiresSpace: false, exclusive: true, title: "Calculate")
    /// CalcKit reads at most this many characters; longer text is never maths.
    static let maxLength = 256

    let id = CalcProvider.providerID
    var keywords: [ProviderKeyword] { isEnabled ? [CalcProvider.keyword] : [] }

    let format: NumberFormat
    private let rateSource: @MainActor () -> (any CurrencyRateSource)?
    private(set) var isEnabled = true
    private weak var host: (any ProviderHost)?
    /// The row of the latest answer, for `item(for:)`.
    private var lastAnswer: Item?

    init(format: NumberFormat, rateSource: @escaping @MainActor () -> (any CurrencyRateSource)? = { nil }) {
        self.format = format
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

    /// The answer row for a query, or nil when there is nothing to show.
    func answer(for query: Query) -> Item? {
        guard isEnabled else { return nil }
        let text = query.text
        guard !text.isEmpty, text.utf8.count <= CalcProvider.maxLength else { return nil }
        let forced = query.keyword != nil
        // The cheap gate first: for ordinary typing this is the whole cost.
        guard forced || Calculator.looksLikeMath(text) else { return nil }
        guard let result = evaluate(text, forced: forced), forced || !result.isTrivial else { return nil }
        return Item(id: CalcProvider.answerID, kind: .calculation, title: result.display,
                    subtitle: CalcProvider.normalised(text), icon: .symbol("equal.square"),
                    payload: .text(result.plain))
    }

    /// CalcKit's value for `text`. `forced` restores the "=" the router removed, which is what
    /// tells the kit to answer "pi" or "e" on their own.
    func evaluate(_ text: String, forced: Bool) -> CalcResult? {
        let rates = rateSource().map { RateBridge(source: $0) }
        return Calculator(format: format, rates: rates).evaluate(forced ? "=" + text : text)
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
