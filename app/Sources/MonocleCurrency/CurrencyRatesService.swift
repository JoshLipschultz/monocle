import Foundation
import MonocleCore
import CurrencyKit

/// What a settings window needs to know about the exchange rates. A value: read it again
/// after `CurrencyRatesStatusSource.onChange` fires.
public struct CurrencyRatesStatus: Sendable, Equatable {
    /// The day the rates were published for, as noon UTC of that day (see
    /// `CurrencyRatesService.ratesDate`); nil while there are no rates.
    public var ratesDate: Date?
    /// The same day as "YYYY-MM-DD".
    public var ratesDay: String?
    /// Whole UTC days between the rates' day and now, never negative.
    public var ageInDays: Int?
    /// Rates are loaded and more than four days old (a weekend plus a bank holiday is not stale).
    public var isStale: Bool
    /// UTC day of the last successful fetch, "YYYY-MM-DD".
    public var lastFetchDay: String?
    /// A fetch is running right now.
    public var isUpdating: Bool
    /// The "currency.enabled" setting.
    public var automaticUpdates: Bool
    /// One line for the rates: "Rates from Nov 27, 2026, 1 day old".
    public var summary: String
    /// One line for the last update: "Updated to the rates from Nov 27, 2026".
    public var lastUpdate: String

    public var isAvailable: Bool { ratesDate != nil }
}

/// Rates date, staleness and "update now" for a settings UI. Provided by MonocleCurrency
/// through `registrar.provide(CurrencyRatesStatusSource.self, ...)`.
///
/// Only code that imports MonocleCurrency can name this protocol (today: the composition
/// root). MonocleSettingsUI gets the same information from the module's settings page.
@MainActor
public protocol CurrencyRatesStatusSource: AnyObject {
    /// Cheap (memory only). The age is computed against the clock at the moment of the call.
    var ratesStatus: CurrencyRatesStatus { get }
    /// The "currency.enabled" setting: fetch automatically, once a day. Setting it saves it.
    var automaticUpdatesEnabled: Bool { get set }
    /// Fetches now, in the background, whatever the daily limit and the setting say
    /// (an explicit request). Returns at once; `onChange` fires when it starts and ends.
    func updateNow()
    /// Called on the main actor whenever `ratesStatus` may have changed. One listener.
    var onChange: (@MainActor () -> Void)? { get set }
}

/// The module's one object: the frozen `CurrencyRateSource` for the calculator, the status
/// source for settings, and the owner of the load, the daily refresh and the timer.
///
/// Threading: main actor. `rate(from:to:)` is the keystroke path and only reads memory (one
/// uncontended lock inside `RateStore`, two dictionary lookups, a division). Reading the cache
/// file and fetching happen in tasks off the main thread; their results are applied back here.
@MainActor
final class CurrencyRatesService: CurrencyRateSource, CurrencyRatesStatusSource {
    let store: RateStore
    private let settings: SettingsStore
    private let locale: Locale

    private var loadTask: Task<Void, Never>?
    private var timer: Timer?
    private var observation: SettingsStore.Observation?
    private var isStarted = false
    private var isStopped = false
    private var updatesInFlight = 0

    /// Result of the last fetch that was actually attempted (or of the last explicit request).
    private(set) var lastOutcome: RefreshOutcome?
    /// The most recent background refresh this object scheduled. Tests await it.
    private(set) var lastScheduledRefresh: Task<RefreshOutcome?, Never>?
    private(set) var knownCurrencies: [String] = []
    var onChange: (@MainActor () -> Void)?
    /// The module's own listener (it tells the settings window that the Currency page
    /// changed). Separate from `onChange`, which belongs to whoever looks the service up.
    var onStatusChange: (@MainActor () -> Void)?

    private func notifyChange() {
        onChange?()
        onStatusChange?()
    }

    init(store: RateStore, settings: SettingsStore, locale: Locale = .current) {
        self.store = store
        self.settings = settings
        self.locale = locale
    }

    // MARK: CurrencyRateSource (keystroke path: memory only)

    func rate(from: String, to: String) -> Double? {
        guard let decimal = store.rate(from: from, to: to) else { return nil }
        let value = NSDecimalNumber(decimal: decimal).doubleValue
        return value.isFinite && value > 0 ? value : nil
    }

    /// The rates' day as **noon UTC** of that day. The service publishes a calendar day, not an
    /// instant; noon UTC falls on that same calendar day in every time zone from UTC-11 to
    /// UTC+11, so a caller that formats it in local time shows the right day (midnight UTC
    /// would show the day before anywhere west of Greenwich).
    var ratesDate: Date? { store.ratesDate.map(Self.noonUTC) }

    static func noonUTC(_ day: RateDate) -> Date {
        Date(timeIntervalSince1970: TimeInterval(day.daysSinceEpoch) * 86_400 + 43_200)
    }

    // MARK: Lifecycle

    /// Called from `registrar.onStart`. Returns at once: the cache is read off the main
    /// thread, then (only if the setting is on) one refresh is attempted, which CurrencyKit
    /// turns into no request at all when today's rates were already fetched. With an interval,
    /// also starts the repeating check. The returned task ends when both are done.
    @discardableResult
    func start(timerInterval: TimeInterval? = nil) -> Task<Void, Never> {
        let load = beginLoad()
        guard !isStarted else { return load }
        isStarted = true
        isStopped = false
        observation = settings.observe { [weak self] old, new in
            guard let self else { return }
            let was = CurrencyOptions.read(old).enabled, now = CurrencyOptions.read(new).enabled
            guard was != now else { return }
            if now { self.tick() }          // switched on: catch up now instead of at the next check
            self.notifyChange()
        }
        if let timerInterval, timerInterval > 0 {
            let timer = Timer(timeInterval: timerInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            timer.tolerance = timerInterval / 10
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        let first = tick()
        return Task { await load.value; _ = await first.value }
    }

    /// Called from `registrar.onStop`. Nothing to flush: CurrencyKit writes the cache as part
    /// of each successful refresh.
    func stop() {
        isStarted = false
        isStopped = true
        timer?.invalidate()
        timer = nil
        observation?.cancel()
        observation = nil
    }

    var isTimerScheduled: Bool { timer?.isValid ?? false }

    /// The periodic check, also run once at start and when the setting is switched on.
    /// Does nothing when the setting is off; otherwise asks CurrencyKit, which fetches at most
    /// once per UTC day and waits an hour after a failure, so most checks only read memory.
    @discardableResult
    func tick() -> Task<RefreshOutcome?, Never> {
        schedule(force: false)
    }

    /// The menu command and the settings button: one fetch now, regardless of the daily limit
    /// and of the automatic-update setting.
    func updateNow() {
        schedule(force: true)
    }

    @discardableResult
    private func schedule(force: Bool) -> Task<RefreshOutcome?, Never> {
        let load = beginLoad()
        let task = Task { [weak self] () -> RefreshOutcome? in
            // Never before the cache is in memory: without its "fetched on" day the store
            // would fetch again on a day it already fetched.
            await load.value
            guard let self, !self.isStopped else { return nil }
            // The setting is read here, at refresh time, not when the module registered.
            guard force || self.automaticUpdatesEnabled else { return nil }
            return await self.refresh(force: force)
        }
        lastScheduledRefresh = task
        return task
    }

    private func beginLoad() -> Task<Void, Never> {
        if let loadTask { return loadTask }
        let store = self.store
        let task = Task { [weak self] in
            await Task.detached(priority: .utility) { _ = store.load() }.value   // file I/O off the main thread
            self?.ratesDidChange()
        }
        loadTask = task
        return task
    }

    private func refresh(force: Bool) async -> RefreshOutcome {
        updatesInFlight += 1
        notifyChange()
        let outcome = await store.refresh(force: force)     // the store hops off the main actor
        updatesInFlight -= 1
        switch outcome {
        case .refreshed, .failed:
            lastOutcome = outcome
            if case .failed(let failure) = outcome { Log.line("currency: update failed (\(Self.logText(failure)))") }
        case .notDue, .throttled:
            // Nothing was attempted: keep what the last real attempt said.
            if force { lastOutcome = outcome }
        }
        ratesDidChange()
        return outcome
    }

    private func ratesDidChange() {
        knownCurrencies = store.table.map { $0.rates.keys.sorted() } ?? []
        notifyChange()
    }

    // MARK: Status

    var automaticUpdatesEnabled: Bool {
        get { CurrencyOptions.read(settings.settings).enabled }
        set {
            guard newValue != automaticUpdatesEnabled else { return }
            settings.update { CurrencyOptions.setEnabled(newValue, in: &$0) }
        }
    }

    var ratesStatus: CurrencyRatesStatus {
        let status = store.status
        let updating = updatesInFlight > 0
        let automatic = automaticUpdatesEnabled
        return CurrencyRatesStatus(
            ratesDate: status.ratesDate.map(Self.noonUTC),
            ratesDay: status.ratesDate?.description,
            ageInDays: status.ageInDays,
            isStale: status.isStale,
            lastFetchDay: status.fetchedOn?.description,
            isUpdating: updating,
            automaticUpdates: automatic,
            summary: summaryText(status),
            lastUpdate: lastUpdateText(status, updating: updating, automatic: automatic))
    }

    private func formatted(_ day: RateDate) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter.string(from: Self.noonUTC(day))
    }

    private func summaryText(_ status: RateStatus) -> String {
        guard let day = status.ratesDate else { return "No exchange rates yet" }
        var text = "Rates from \(formatted(day))"
        switch status.ageInDays ?? 0 {
        case 0: break
        case 1: text += ", 1 day old"
        case let days: text += ", \(days) days old"
        }
        if status.isStale { text += " (may be out of date)" }
        return text
    }

    /// - Parameter labelled: true for the settings page, where the line stands next to the label
    ///   "Last checked" and must not repeat it.
    private func lastUpdateText(_ status: RateStatus, updating: Bool, automatic: Bool, labelled: Bool = false) -> String {
        if updating { return "Updating…" }
        switch lastOutcome {
        case .refreshed(let day, let changed, let persisted):
            var text = changed ? (labelled ? "New rates received" : "Updated to the rates from \(formatted(day))") : "Already up to date"
            if !persisted { text += " (could not be saved; they will be fetched again after a relaunch)" }
            return text
        case .notDue:
            return "Already checked today"
        case .throttled:
            return "The last attempt failed a short while ago; trying again later"
        case .failed(let failure):
            switch failure {
            case .transport: return "Could not reach the exchange-rate service"
            case .decoding, .implausibleDate: return "The exchange-rate service sent an answer Monocle could not use"
            case .badEndpoint: return "The exchange-rate service address is not valid"
            }
        case nil:
            if let fetched = status.fetchedOn { return labelled ? formatted(fetched) : "Last checked \(formatted(fetched))" }
            return automatic ? (labelled ? "Not yet" : "Not updated yet") : "Automatic updates are off"
        }
    }

    /// The rates' day and age for the settings page, next to the label "Rates":
    /// "Nov 27, 2026 (1 day old)". (The launcher's subtitle says "Rates from Nov 27, 2026".)
    private func ratesValue(_ status: RateStatus) -> String {
        guard let day = status.ratesDate else { return "No exchange rates yet" }
        var notes: [String] = []
        switch status.ageInDays ?? 0 {
        case 0: break
        case 1: notes.append("1 day old")
        case let days: notes.append("\(days) days old")
        }
        if status.isStale { notes.append("may be out of date") }
        return formatted(day) + (notes.isEmpty ? "" : " (" + notes.joined(separator: ", ") + ")")
    }

    /// For the log: the kind of failure only. The transport's error text can carry a URL and
    /// is not needed to tell the cases apart.
    private static func logText(_ failure: RefreshFailure) -> String {
        switch failure {
        case .badEndpoint: return "bad endpoint"
        case .transport: return "transport"
        case .decoding: return "unusable response"
        case .implausibleDate: return "implausible date"
        }
    }

    // MARK: Settings page

    private var serviceHost: String {
        URL(string: store.configuration.endpoint.latestURL)?.host ?? "the exchange-rate service"
    }

    /// The fields of Settings > Currency, asked again each time the page is shown.
    func settingsFields() -> [SettingsField] {
        [
            SettingsField(id: "enabled", label: "Update exchange rates automatically",
                          help: "Fetches daily reference rates from \(serviceHost) once a day. Conversions use the rates saved on this Mac, so they also work offline.",
                          kind: .toggle,
                          get: { [weak self] in .bool(self?.automaticUpdatesEnabled ?? true) },
                          set: { [weak self] value in self?.automaticUpdatesEnabled = value.boolValue ?? true }),
            SettingsField(id: "rates", label: "Rates",
                          help: "Daily reference rates, not live market rates.",
                          kind: .info,
                          get: { [weak self] in .string(self.map { $0.ratesValue($0.store.status) } ?? "") }),
            SettingsField(id: "lastUpdate", label: "Last checked", kind: .info,
                          get: { [weak self] in
                              guard let self else { return .string("") }
                              return .string(self.lastUpdateText(self.store.status, updating: self.updatesInFlight > 0,
                                                                 automatic: self.automaticUpdatesEnabled, labelled: true))
                          }),
            // The label repeats the button's title, so the settings window leaves the label column empty.
            SettingsField(id: "update", label: "Update Now",
                          help: "Fetches the latest rates once, even when automatic updates are off.",
                          kind: .button(title: "Update Now"),
                          get: { .null },
                          set: { [weak self] _ in self?.updateNow() }),
        ]
    }
}
