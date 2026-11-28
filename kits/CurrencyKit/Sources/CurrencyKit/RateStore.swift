import Foundation
import Synchronization

/// Where the rates currently in memory came from.
public enum RateSource: Sendable, Equatable {
    /// Nothing loaded: every conversion answers "unavailable".
    case none
    case cache
    case fallback
    case network
}

/// A snapshot of what the store holds, for an "as of 27 Nov" label or a
/// "rates may be out of date" hint.
public struct RateStatus: Sendable, Equatable {
    public let source: RateSource
    /// The day the rates were published for; nil when unavailable.
    public let ratesDate: RateDate?
    /// Whole UTC days between `ratesDate` and now, never negative; nil when
    /// unavailable.
    public let ageInDays: Int?
    /// True when rates are loaded and older than `Configuration.staleAfterDays`.
    public let isStale: Bool
    /// UTC day of the last successful refresh, if any.
    public let fetchedOn: RateDate?

    public var isAvailable: Bool { ratesDate != nil }
}

/// The answer to one conversion, with the reason when there is none.
public enum Conversion: Sendable, Equatable {
    case value(Decimal, ratesDate: RateDate)
    case unavailable(Reason)

    public enum Reason: Sendable, Equatable {
        /// No rates loaded yet (no cache, no fallback, no refresh so far).
        case noRates
        /// Rates are loaded but have no entry for this code.
        case unknownCurrency(String)
        /// The amount is NaN or the result does not fit in a `Decimal`.
        case outOfRange
    }
}

public enum RefreshOutcome: Sendable, Equatable {
    /// The service answered with a usable table. `ratesDate` is the date of
    /// the table now in memory, `changed` says whether it replaced what was
    /// there, and `persisted` is false when the cache write failed (the new
    /// rates are still used in memory).
    case refreshed(ratesDate: RateDate, changed: Bool, persisted: Bool)
    /// A refresh already succeeded today (UTC); nothing was fetched.
    case notDue
    /// The last attempt failed less than `retryInterval` ago; nothing was
    /// fetched.
    case throttled
    case failed(RefreshFailure)
}

public enum RefreshFailure: Sendable, Equatable {
    /// The endpoint configuration does not produce a valid https URL.
    case badEndpoint
    /// The transport threw; the text is `String(describing:)` of its error.
    case transport(String)
    case decoding(Frankfurter.DecodeError)
    /// The response is dated more than one day after the clock's today.
    case implausibleDate(RateDate)
}

/// Daily reference rates with offline conversion.
///
/// Life cycle:
/// 1. Create it (no I/O).
/// 2. Call `load()` once at start-up, off the main thread: it reads the
///    cache file and the bundled fallback and keeps the newer table.
/// 3. Call `convert` / `rate` / `conversion` from anywhere, as often as you
///    like. They only read memory.
/// 4. Call `await refreshIfNeeded()` whenever convenient (start-up, panel
///    shown, a timer). It fetches at most once per UTC day.
///
/// Thread safety: a `final class` whose state sits behind one `Mutex`. Every
/// method may be called from any thread or task.
public final class RateStore: RateProvider, Sendable {

    public struct Configuration: Sendable, Equatable {
        /// Base currency to request. Any pair converts through it.
        public var base: String
        public var endpoint: Frankfurter.Endpoint
        /// Rates older than this many days count as stale. The default of 4
        /// tolerates a weekend plus a bank holiday, when no reference rates
        /// are published.
        public var staleAfterDays: Int
        /// Minimum time between attempts after a failed refresh.
        public var retryInterval: TimeInterval

        public init(base: String = "EUR", endpoint: Frankfurter.Endpoint = .default,
                    staleAfterDays: Int = 4, retryInterval: TimeInterval = 3600) {
            self.base = base
            self.endpoint = endpoint
            self.staleAfterDays = staleAfterDays
            self.retryInterval = retryInterval
        }
    }

    /// The bundled-fallback hook: return rates shipped with the app (for
    /// example `try? Frankfurter.decode(dataFromABundledJSONFile)`) or nil.
    /// Called from `load()`, never on the keystroke path.
    public typealias Fallback = @Sendable () -> RateTable?

    private struct State {
        var table: RateTable?
        var source: RateSource = .none
        var fetchedOn: RateDate?
        var lastFailure: Date?
        var inFlight: Task<RefreshOutcome, Never>?
    }

    private let storage: any RateStorage
    private let transport: any RateTransport
    private let clock: any RateClock
    private let fallback: Fallback?
    public let configuration: Configuration
    private let state = Mutex(State())

    /// Performs no I/O. `storage` is usually `FileRateStorage(directory:)`.
    public init(storage: any RateStorage, transport: any RateTransport, clock: any RateClock = SystemRateClock(),
                configuration: Configuration = Configuration(), fallback: Fallback? = nil) {
        self.storage = storage
        self.transport = transport
        self.clock = clock
        self.configuration = configuration
        self.fallback = fallback
    }

    /// Convenience: cache file in `directory` (created on first write).
    public convenience init(directory: URL, transport: any RateTransport, clock: any RateClock = SystemRateClock(),
                            configuration: Configuration = Configuration(), fallback: Fallback? = nil) {
        self.init(storage: FileRateStorage(directory: directory), transport: transport, clock: clock,
                  configuration: configuration, fallback: fallback)
    }

    // MARK: Loading (file I/O; not for the keystroke path)

    /// Reads the cache and the bundled fallback and keeps whichever table is
    /// newer (the cache on a tie); a table already in memory is kept if it is
    /// newer still. A missing, corrupt or wrong-schema cache is simply "no
    /// cache". Never throws. Safe to call again, e.g. to pick up a file
    /// written by another process.
    @discardableResult
    public func load() -> RateStatus {
        let cached = storage.read().flatMap(RateCache.decode)
        let bundled = fallback?()
        let now = clock.now()
        return state.withLock { state in
            var candidates: [(RateTable, RateSource)] = []
            if let table = state.table { candidates.append((table, state.source)) }
            if let cached { candidates.append((cached.table, .cache)) }
            if let bundled { candidates.append((bundled, .fallback)) }
            // First of the newest wins: memory, then cache, then fallback.
            if let best = candidates.enumerated().max(by: { a, b in
                a.element.0.date != b.element.0.date ? a.element.0.date < b.element.0.date : a.offset > b.offset
            })?.element {
                state.table = best.0
                state.source = best.1
            }
            if let fetchedOn = cached?.fetchedOn, state.fetchedOn.map({ $0 < fetchedOn }) ?? true {
                state.fetchedOn = fetchedOn
            }
            return self.status(of: state, now: now)
        }
    }

    // MARK: Keystroke path (memory only)

    /// `RateProvider`: the multiplier from `from` to `to`, or nil when rates
    /// are unavailable or either code is unknown.
    ///
    /// Cost: one uncontended lock, two dictionary lookups, one `Decimal`
    /// division. No I/O, no heap use for upper-case codes, never blocks on a
    /// refresh in progress.
    public func rate(from: String, to: String) -> Decimal? {
        state.withLock { $0.table?.rate(from: from, to: to) }
    }

    /// `amount` of `from` expressed in `to`, unrounded, or nil for "rates
    /// unavailable" (nothing loaded, unknown code, NaN amount, or a result too
    /// large or small for `Decimal`). Never throws.
    ///
    /// Cost: one uncontended lock, two dictionary lookups, one multiplication
    /// and one division. Measured by `BenchmarkTests`.
    public func convert(_ amount: Decimal, from: String, to: String) -> Decimal? {
        state.withLock { $0.table?.convert(amount, from: from, to: to) }
    }

    /// Like `convert`, but says which day's rates were used and why there is
    /// no answer. Same cost on success.
    public func conversion(_ amount: Decimal, from: String, to: String) -> Conversion {
        state.withLock { state in
            guard let table = state.table else { return .unavailable(.noRates) }
            if let value = table.convert(amount, from: from, to: to) { return .value(value, ratesDate: table.date) }
            if !table.contains(from) { return .unavailable(.unknownCurrency(from)) }
            if !table.contains(to) { return .unavailable(.unknownCurrency(to)) }
            return .unavailable(.outOfRange)
        }
    }

    /// The table in memory, for listing available codes or converting many
    /// values without taking the lock each time.
    public var table: RateTable? { state.withLock { $0.table } }

    /// The day the loaded rates were published for.
    public var ratesDate: RateDate? { state.withLock { $0.table?.date } }

    /// Source, date, age and staleness right now.
    public var status: RateStatus {
        let now = clock.now()
        return state.withLock { status(of: $0, now: now) }
    }

    /// True when rates are loaded and older than `staleAfterDays`.
    public var isStale: Bool { status.isStale }

    // MARK: Refreshing (network through the injected transport)

    /// Fetches new rates unless a refresh already succeeded today (UTC) or
    /// the last failure was under `retryInterval` ago.
    ///
    /// - "Today" is the clock's UTC day of the last *successful fetch*, not
    ///   the rates' date, so weekends (when the rates' date stands still) do
    ///   not cause repeated fetching.
    /// - A failed attempt does not use up the day; it only starts the retry
    ///   interval. The interval is kept in memory, so a relaunch may retry
    ///   at once.
    /// - Concurrent calls share one fetch and get the same outcome.
    /// - If the clock moves backwards the recorded day no longer equals
    ///   today and one extra fetch is allowed.
    /// - A fetched table older than the one in memory never replaces it.
    /// - Never throws; failures are values.
    @discardableResult
    public func refreshIfNeeded() async -> RefreshOutcome {
        await refresh(force: false)
    }

    /// With `force: true`, fetches regardless of the once-a-day rule and the
    /// retry interval (for a "refresh now" button). Still shares a fetch
    /// that is already running.
    @discardableResult
    public func refresh(force: Bool) async -> RefreshOutcome {
        let now = clock.now()
        let today = RateDate(utcDayOf: now)
        enum Decision { case finished(RefreshOutcome), wait(Task<RefreshOutcome, Never>) }
        let decision: Decision = state.withLock { state in
            if let running = state.inFlight { return .wait(running) }
            if !force {
                if state.fetchedOn == today { return .finished(.notDue) }
                if let last = state.lastFailure {
                    let elapsed = now.timeIntervalSince(last)
                    if elapsed >= 0, elapsed < configuration.retryInterval { return .finished(.throttled) }
                }
            }
            // The task cannot clear `inFlight` before this assignment
            // because it needs the lock held here.
            let task = Task { await self.performRefresh() }
            state.inFlight = task
            return .wait(task)
        }
        switch decision {
        case let .finished(outcome): return outcome
        case let .wait(task): return await task.value
        }
    }

    private func performRefresh() async -> RefreshOutcome {
        let outcome = await fetchAndCommit()
        let now = clock.now()
        state.withLock { state in
            if case .failed = outcome { state.lastFailure = now } else { state.lastFailure = nil }
            state.inFlight = nil
        }
        return outcome
    }

    private func fetchAndCommit() async -> RefreshOutcome {
        guard let url = Frankfurter.latestRatesURL(base: configuration.base, endpoint: configuration.endpoint) else {
            return .failed(.badEndpoint)
        }
        let data: Data
        do {
            data = try await transport.fetch(url)
        } catch {
            return .failed(.transport(String(describing: error)))
        }
        let fetched: RateTable
        do {
            fetched = try Frankfurter.decode(data, expectedBase: configuration.base)
        } catch {
            return .failed(.decoding(error))
        }
        let today = RateDate(utcDayOf: clock.now())
        guard fetched.date.daysSinceEpoch <= today.daysSinceEpoch + 1 else {
            return .failed(.implausibleDate(fetched.date))
        }
        // Rates become visible to conversions here, before the disk write.
        let (kept, changed): (RateTable, Bool) = state.withLock { state in
            state.fetchedOn = today
            if let current = state.table, current.date > fetched.date { return (current, false) }
            let changed = state.table != fetched
            state.table = fetched
            state.source = .network
            return (fetched, changed)
        }
        var persisted = true
        do {
            try storage.write(RateCache.encode(.init(table: kept, fetchedOn: today)))
        } catch {
            persisted = false
        }
        return .refreshed(ratesDate: kept.date, changed: changed, persisted: persisted)
    }

    private func status(of state: borrowing State, now: Date) -> RateStatus {
        guard let table = state.table else {
            return RateStatus(source: .none, ratesDate: nil, ageInDays: nil, isStale: false, fetchedOn: state.fetchedOn)
        }
        let age = max(0, RateDate(utcDayOf: now).daysSinceEpoch - table.date.daysSinceEpoch)
        return RateStatus(source: state.source, ratesDate: table.date, ageInDays: age,
                          isStale: age > configuration.staleAfterDays, fetchedOn: state.fetchedOn)
    }
}
