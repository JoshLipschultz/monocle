# CurrencyKit

Daily reference exchange rates with offline conversion, for Monocle's quick-maths and currency answers.
Pure logic: Foundation and Synchronization only, no AppKit, no third-party code, Swift 6 language mode.

The kit never touches the network, the disk or the clock on its own. Each goes through a small injected protocol:

| Side effect | Protocol | Real implementation | Used in tests |
|---|---|---|---|
| Network | `RateTransport` | `URLSessionRateTransport` | scripted fake only |
| Cache file | `RateStorage` | `FileRateStorage(directory:)` | temporary directories and an in-memory fake |
| Time | `RateClock` | `SystemRateClock` | settable fake |
| Bundled rates | `RateStore.Fallback` closure | supplied by the app | closures returning fixture tables |

## What it does

- `RateStore` loads a cached rates file from an injected directory, converts between any two currencies through the base currency, reports the rates' date, age and staleness, and refreshes at most once per UTC day through the injected transport.
- `Frankfurter` builds the request URL and decodes the "latest rates" JSON shape `{"amount":1.0,"base":"EUR","date":"YYYY-MM-DD","rates":{"USD":1.08,...}}`.
- `CurrencyTable` and `CurrencyParser` map user text (`$`, `usd`, `dollars`, `€`, `quid`, `¥`, `yen`, `swiss francs`, ...) to ISO codes, with names, symbols and minor-unit rounding for 43 currencies.
- `RateProvider` is the one-method protocol a calculator depends on.

## API

```swift
public protocol RateProvider: Sendable {
    func rate(from: String, to: String) -> Decimal?      // nil = cannot convert
}

public final class RateStore: RateProvider, Sendable {
    init(directory: URL, transport: any RateTransport, clock: any RateClock = SystemRateClock(),
         configuration: Configuration = Configuration(), fallback: Fallback? = nil)
    init(storage: any RateStorage, transport: ..., clock: ..., configuration: ..., fallback: ...)

    @discardableResult func load() -> RateStatus          // file I/O; call once at start-up, off the main thread

    // Keystroke path: memory only, synchronous, any thread, never throws
    func rate(from: String, to: String) -> Decimal?
    func convert(_ amount: Decimal, from: String, to: String) -> Decimal?
    func conversion(_ amount: Decimal, from: String, to: String) -> Conversion   // value + rates date, or the reason
    var status: RateStatus { get }                        // source, ratesDate, ageInDays, isStale, fetchedOn
    var ratesDate: RateDate? { get }
    var isStale: Bool { get }
    var table: RateTable? { get }

    // Network through the injected transport; never throws
    @discardableResult func refreshIfNeeded() async -> RefreshOutcome
    @discardableResult func refresh(force: Bool) async -> RefreshOutcome
}

public enum CurrencyParser { static func code(for text: String) -> String? }
public enum CurrencyTable {
    static let all: [Info]                                // code, name, symbol, minorUnits, aliases
    static func info(for code: String) -> Info?
    static func rounded(_ amount: Decimal, code: String) -> Decimal
}
public enum Frankfurter {
    static func latestRatesURL(base: String, endpoint: Endpoint = .default) -> URL?
    static func decode(_ data: Data, expectedBase: String? = nil) throws(DecodeError) -> RateTable
}
public struct RateTable: RateProvider { base, date, rates; rate(from:to:); convert(_:from:to:); contains(_:) }
public struct RateDate          // a calendar day, strict "YYYY-MM-DD", UTC day of a Date
public enum RateCache           // schemaVersion, encode, decode
public struct FileRateStorage: RateStorage
public struct URLSessionRateTransport: RateTransport
```

### Example

```swift
let store = RateStore(
    directory: appSupport.appendingPathComponent("Currency"),
    transport: URLSessionRateTransport(),
    fallback: { bundledJSON.flatMap { try? Frankfurter.decode($0) } }   // optional
)

// Start-up, off the main thread:
store.load()
Task { await store.refreshIfNeeded() }

// Per keystroke, e.g. for "20 quid in $":
if let from = CurrencyParser.code(for: "quid"),          // "GBP"
   let to = CurrencyParser.code(for: "$"),               // "USD"
   let value = store.convert(20, from: from, to: to) {
    let shown = CurrencyTable.rounded(value, code: to)   // 25.89
    let asOf = store.ratesDate                           // 2026-11-27
} else {
    // "rates unavailable"
}
```

A calculator that only wants a multiplier takes `any RateProvider` and calls `rate(from:to:)`; `amountInTo = amountInFrom * rate`. Prefer `convert` when you have the store: it multiplies before dividing, so 100 EUR at 1.08 is exactly 108.

## Behaviour worth knowing

**No rates yet.** Before `load()`, with an empty directory, or with an unreadable cache, `rate` and `convert` return nil and `conversion` returns `.unavailable(.noRates)`. Nothing on the keystroke path throws or does I/O. Even same-currency conversion is nil while no rates are loaded.

**nil from `convert`** means one of: no rates loaded; a code with no rate; a NaN amount; or a result whose exponent does not fit a `Decimal` (beyond roughly 1e-128...1e165). `conversion` tells these cases apart. Every other amount is answered correctly, which plain `Decimal` arithmetic does not manage: on this toolchain Foundation's `*` wraps the exponent on underflow (1e-127 x 1.08 comes back as 1.08e129) and its `/` silently drops the divisor's digits when the operands' exponents are far apart (1e37 / 163.42 comes back as 1e35). `RateTable` therefore multiplies and divides exponent-0 significands and carries the exponents itself. Inexact quotients keep more than 30 significant digits.

**Same currency.** A known currency converted to itself returns the amount untouched (and rate exactly 1).

**Once per day.** The limit is keyed on the UTC day of the last *successful fetch* (stored in the cache as `fetchedOn`), not on the rates' date, so a weekend with unchanged rates costs one request per day, not one per call. A failed attempt does not use up the day; it starts `retryInterval` (default one hour, kept in memory only, so a relaunch may retry immediately). Concurrent callers share one request. `refresh(force: true)` bypasses both limits.

**What a refresh accepts.** The response must decode, be for the requested base, and be dated no later than one day after the clock's today. A table older than the one in memory never replaces it, but still counts as today's fetch. New rates are visible to conversions before the cache write; if the write fails the outcome says `persisted: false` and the rates are used anyway.

**Staleness.** `ageInDays` is whole UTC days between the rates' date and now, clamped at 0. `isStale` is true above `staleAfterDays` (default 4, which tolerates a weekend plus a bank holiday).

**Cache file.** `rates-v1.json` in the injected directory, written with `Data.WritingOptions.atomic` (temporary file, then rename). Format: `{"schema":1,"base":"EUR","date":"2026-11-27","fetchedOn":"2026-11-28","rates":{"USD":"1.08",...}}` with rates as exact decimal strings. A file with any other `schema`, or one that is corrupt in any way, is treated as no cache; it is not deleted and not rewritten until the next successful refresh. To change the format, bump `RateCache.schemaVersion`; the version is in the file name, so old and new builds do not overwrite each other.

**Fallback hook.** `load()` calls the `fallback` closure and keeps whichever of cache and fallback is newer (cache on a tie). No rates file is bundled with the kit; the app decides whether to ship one.

**Decoder.** Strict about structure, tolerant about entries. Missing or malformed `base`, `date` or `rates`, a non-positive `amount`, duplicate keys, a base other than the one requested, truncated or non-JSON input, input over 1 MiB or nested deeper than 8 levels are all errors. A single rate that is a string, null, zero, negative or absurd (outside 1e-30...1e30) is dropped and the rest are kept. `amount` other than 1 divides the rates. Numbers are parsed as decimal text and never pass through `Double`.

**Text parser, ambiguous inputs.** `$`, `dollar`, `buck` are USD; `¥` and `yen` are JPY (yuan is `cn¥`, `yuan`, `rmb`, `元`); `£`, `pound`, `quid` are GBP; `franc` is CHF; `peso` is MXN; `rupee` is INR; `crown` and `krona` are SEK. Bare `kr` and `krone` are rejected because four currencies share them. The text must be the currency alone; splitting "100 usd" is the calculator's job. Three-letter codes not in the table are rejected by the parser (so "the" is not a currency) but still convert if passed to the store as codes.

## Cost on the keystroke path

Measured by `BenchmarkTests` on this machine (Apple Silicon, release build; debug builds are slower, and the numbers are printed on every test run):

| Call | Cost |
|---|---|
| `RateStore.convert` / `rate` | 0.6 to 2 µs (the benchmark loop also adds each result to a running `Decimal`): one uncontended lock, two dictionary lookups, `Decimal` multiply and divide (the division dominates) |
| `RateStore.convert`, same currency | about 0.2 µs |
| `RateStore.convert`, unknown code | about 0.05 µs |
| `RateStore.status` | about 0.02 µs |
| `CurrencyParser.code`, already lower case or a symbol | about 0.015 µs: one dictionary lookup |
| `CurrencyParser.code`, needs trimming and case folding | about 0.08 µs |
| `CurrencyParser.code`, miss | about 0.2 µs |
| `CurrencyTable.rounded` | about 0.3 µs |

Three-letter codes fit Swift's inline string form, so no heap allocation is expected on the lookup path; that is reasoned, not measured with an allocation counter. Off the keystroke path: decoding a 30-currency response or cache file takes about 25 to 40 µs, encoding about 14 µs.

## Verified by tests

`swift test` runs 78 tests, all with fakes and temporary directories:

- Frankfurter URL builder: default, custom endpoint and parameter, bad bases, non-https endpoints.
- Frankfurter decoder against fixture JSON: the documented shape with 30 currencies; exact decimals; optional and scaled `amount`; base echo and mismatch; invalid dates; missing or mistyped fields; dropped bad entries; duplicate keys; extra keys, white space, escapes and a byte-order mark; every truncation of a valid document; about 35 malformed documents; invalid UTF-8 and binary input; size and depth bounds.
- Currency parser: the brief's examples, case, white space, plurals, symbols, junk, and a check that every code, name and alias resolves to its own currency with no alias claimed twice.
- Rate table: cross rates, identity, absurd rates dropped, full-precision small rates kept, deterministic handling of codes that differ only in case, precision better than 30 digits for everyday amounts, and a sweep of about 51,000 conversions (amount exponents -128...127, every currency pair of an ordinary table and of a table with rates at the accepted extremes 1e-30, 1e30 and 38-digit rates) in which every answer is checked against double arithmetic and a refusal is allowed only near the edge of `Decimal`'s range.
- Cache: deterministic encoding, exact round trips, schema versioning, every truncation of a valid file, corrupt variants.
- Real `FileRateStorage` in a temporary directory: directory creation, atomic replacement with no stray files, defensive reads (empty, oversized, a directory in the way), reported write failures, and concurrent writers and readers never seeing a torn file.
- `RateStore`: no cache yet; no I/O in `init`; loading; corrupt cache left in place; fallback precedence; age and staleness at UTC boundaries; once-per-day refresh including across a relaunch and a weekend; failures (transport, non-JSON, empty rates, wrong base, implausible date) keeping the old rates and being throttled; forced refresh; clock moving backwards; cache write failure; bad endpoint; custom base; twenty concurrent refreshes sharing one request while conversions keep answering; readers and refreshers on many threads.
- `URLSessionRateTransport`: only its pre-flight check (non-https URLs are refused before any request is made).
- The adversarial reviewer's tests (`AdversarialReviewTests.swift`) are kept unmodified and pass.

## NOT verified

- **The live Frankfurter endpoint.** No network was available. The default URL `https://api.frankfurter.dev/v1/latest?base=EUR` (host, path and the `base` parameter name) is recalled, not checked; older deployments of the service used a different host and `from=`. All three parts are configurable through `Frankfurter.Endpoint`. Check with one real request before relying on it.
- **The live response shape.** The decoder is tested against fixture JSON written by hand to the documented shape, not against a captured response.
- **`URLSessionRateTransport.fetch` itself**: the request, timeout behaviour, status handling and size cap have never run.
- **The service's terms, rate limits and publication time.** The once-per-UTC-day rule may fetch a few hours before the day's rates are published; the next day's fetch picks them up.
- **Crash safety of the atomic write under power loss.** The kit relies on Foundation's atomic write; tests cover concurrent readers and writers, not a kill mid-write.
- **Two app processes sharing one cache directory**: each write is atomic, but the two do not coordinate refreshes.
- **Currency names, symbols and minor units** come from memory of ISO 4217 and common usage, not from a checked source.
- Release-build timings are from one run on one machine.
