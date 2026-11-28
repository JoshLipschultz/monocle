import Foundation

/// Request builder and response decoder for the Frankfurter reference-rates
/// API ("latest rates with a base currency").
///
/// Response shape handled:
/// `{"amount":1.0,"base":"EUR","date":"YYYY-MM-DD","rates":{"USD":1.08,...}}`
///
/// UNVERIFIED: this kit was written with no network access. The default
/// host, path and query parameter name below are recalled, not checked
/// against the live service; all three are configurable through `Endpoint`.
public enum Frankfurter {

    /// Where to ask. Change any part without touching the decoder.
    public struct Endpoint: Sendable, Equatable {
        /// Full URL of the "latest" resource, without a query.
        public var latestURL: String
        /// Name of the query parameter that carries the base currency.
        public var baseParameter: String

        public init(latestURL: String = "https://api.frankfurter.dev/v1/latest", baseParameter: String = "base") {
            self.latestURL = latestURL
            self.baseParameter = baseParameter
        }

        /// The recalled, unverified default: `https://api.frankfurter.dev/v1/latest?base=EUR`.
        public static let `default` = Endpoint()
    }

    /// Builds the request URL, e.g. `.../latest?base=EUR`. Nil when `base`
    /// is not a three-letter code or the endpoint is not a usable https URL.
    /// Building a URL performs no I/O.
    public static func latestRatesURL(base: String, endpoint: Endpoint = .default) -> URL? {
        guard let base = CurrencyCode.normalise(base),
              var components = URLComponents(string: endpoint.latestURL),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              !endpoint.baseParameter.isEmpty else { return nil }
        var items = (components.queryItems ?? []).filter { $0.name != endpoint.baseParameter }
        items.append(URLQueryItem(name: endpoint.baseParameter, value: base))
        components.queryItems = items
        components.fragment = nil
        return components.url
    }

    public enum DecodeError: Error, Sendable, Equatable {
        /// Empty, larger than 1 MiB, nested too deeply, or not valid JSON.
        case notJSON
        /// Valid JSON whose top level is not an object.
        case notAnObject
        /// A top-level key or a currency code appears twice.
        case duplicateKey(String)
        /// A required field is absent or has the wrong type or format.
        case invalidField(String)
        /// The response is for a different base than the one requested.
        case baseMismatch(expected: String, actual: String)
        /// `rates` held nothing usable besides the base.
        case noUsableRates
    }

    /// Decodes a "latest" response into a `RateTable`.
    ///
    /// Strict about structure, tolerant about individual entries:
    /// - `base` (three letters), `date` (a real `YYYY-MM-DD` day) and `rates`
    ///   (an object) are required; duplicates of any top-level key or of a
    ///   currency code (compared without case) reject the response.
    /// - `amount` is optional and defaults to 1; when present it must be a
    ///   positive number and every rate is divided by it, so a response for
    ///   `amount: 10` still yields per-unit rates.
    /// - A rate that is not a JSON number, is not positive, or is absurd
    ///   (see `RateTable.init`) is dropped; the response is rejected only if
    ///   nothing usable is left.
    /// - Numbers are read as decimal text and never pass through `Double`.
    /// - Unknown extra top-level keys are ignored.
    ///
    /// `expectedBase`: pass the base you asked for to reject a response for
    /// any other base.
    public static func decode(_ data: Data, expectedBase: String? = nil) throws(DecodeError) -> RateTable {
        guard let root = MiniJSON.parse(data) else { throw .notJSON }
        guard let members = root.members else { throw .notAnObject }

        var fields: [String: MiniJSON.Value] = [:]
        for member in members {
            let key = member.key, value = member.value
            guard fields.updateValue(value, forKey: key) == nil else { throw .duplicateKey(key) }
        }

        guard case let .string(baseText)? = fields["base"], let base = CurrencyCode.normalise(baseText) else {
            throw .invalidField("base")
        }
        if let expectedBase {
            let expected = CurrencyCode.normalise(expectedBase) ?? expectedBase
            guard expected == base else { throw .baseMismatch(expected: expected, actual: base) }
        }
        guard case let .string(dateText)? = fields["date"], let date = RateDate(dateText) else {
            throw .invalidField("date")
        }

        var amount: Decimal = 1
        if let amountValue = fields["amount"] {
            guard case let .number(text) = amountValue, let parsed = StrictDecimal.parse(text),
                  RateTable.isUsable(parsed) else { throw .invalidField("amount") }
            amount = parsed
        }

        guard let rateMembers = fields["rates"]?.members else { throw .invalidField("rates") }
        var rates: [String: Decimal] = [:]
        rates.reserveCapacity(rateMembers.count)
        var seen = Set<String>()
        for member in rateMembers {
            let key = member.key, value = member.value
            guard let code = CurrencyCode.normalise(key) else { continue }
            guard seen.insert(code).inserted else { throw .duplicateKey(code) }
            guard case let .number(text) = value, let parsed = StrictDecimal.parse(text), parsed > 0 else { continue }
            let perUnit = amount == 1 ? parsed : parsed / amount
            guard !perUnit.isNaN else { continue }
            rates[code] = perUnit
        }
        guard let table = RateTable(base: base, date: date, rates: rates) else { throw .noUsableRates }
        return table
    }
}
