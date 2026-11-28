import Foundation
import MonocleCore
import CurrencyKit

/// Cached daily reference exchange rates (SPEC 10), so conversion is local and instant.
///
/// What it registers:
/// - the frozen `CurrencyRateSource` service (MonocleCalc reads it at query time): answers from
///   memory only, backed by CurrencyKit's `RateStore` whose cache file is
///   `<storage>/Modules/Currency/rates-v1.json`;
/// - `CurrencyRatesStatusSource` (declared in this module): rates date, age, staleness, the last
///   update's result, and "update now";
/// - a settings page "Currency": the automatic-update switch, the rates' date and age, the last
///   update's result, and an Update Now button. This is how the settings window shows the state
///   today, because MonocleSettingsUI cannot import this module's status protocol;
/// - the status-menu command "Update Exchange Rates".
///
/// The setting is `Settings.modules["Currency"].enabled` ("currency.enabled"), default on. It
/// gates the AUTOMATIC fetch only (at start and on a check every 15 minutes; at most one request per UTC day and an hour's
/// wait after a failure, both rules are CurrencyKit's). Turned off, nothing is fetched on Monocle's own initiative; rates
/// already saved keep answering, and the explicit "Update Exchange Rates" command still fetches
/// once, because the user asked for exactly that.
///
/// Nothing happens in `register`: the cache is read and the timer started from
/// `registrar.onStart`, off the main thread, and stopped from `registrar.onStop`. No rates are
/// bundled with the app, so until the first successful fetch every conversion is "unavailable".
///
/// UNVERIFIED, read before relying on it:
/// - **The live fetch has never run.** `URLSessionRateTransport` is constructed in `register`
///   and nowhere else, and no test invokes it; every test injects a fake transport and fixture
///   JSON. The endpoint (`https://api.frankfurter.dev/v1/latest?base=EUR`), the shape of its
///   real answer, its status handling, time-outs and terms of use are CurrencyKit's recollection,
///   not checked (see the kit's README, "NOT verified"). Make one real request by hand, or pick
///   Update Exchange Rates once and look at Settings > Currency, before trusting it.
/// - The repeating `Timer` and the menu command in a running app (the app is never launched by
///   tests; they call `tick()` and the command's closure directly).
/// - Behaviour across sleep and wake: a timer that was due during sleep fires late, which only
///   delays the daily check.
public enum CurrencyModule: MonocleModule {
    public static let moduleName = "Currency"
    public static let isImplemented = true

    /// The status menu's command. Also the label tests look for.
    static let menuCommandTitle = "Update Exchange Rates"
    /// How often the running app asks "is a refresh due?". The answer is almost always no and
    /// costs a memory read: CurrencyKit fetches at most once per UTC day and waits an hour after
    /// a failure. Deliberately shorter than that hour: a check aligned with the retry window
    /// would land just inside it and push the retry after a failed start out to two hours.
    static let checkInterval: TimeInterval = 900

    public static func register(in registrar: ModuleRegistrar) {
        // The one place the real network transport is constructed. It is not called here:
        // the first request happens after `onStart`, in the background, if the setting is on.
        install(in: registrar, transport: URLSessionRateTransport(), timerInterval: checkInterval)
    }

    /// Everything `register` does, with the transport injected. Tests call this with a fake
    /// transport (and usually no timer) so that no test can reach the network.
    @discardableResult
    @MainActor static func install(in registrar: ModuleRegistrar, transport: any RateTransport,
                        timerInterval: TimeInterval? = nil,
                        configuration: RateStore.Configuration = RateStore.Configuration(),
                        locale: Locale = .current) -> CurrencyRatesService {
        let store = RateStore(directory: registrar.storage.moduleDirectory(moduleName), transport: transport,
                              clock: RateClockAdapter(clock: registrar.clock), configuration: configuration)
        let service = CurrencyRatesService(store: store, settings: registrar.settings, locale: locale)

        registrar.provide(CurrencyRateSource.self, service)
        registrar.provide(CurrencyRatesStatusSource.self, service)
        // The Currency page of the settings window follows an update as it starts and ends.
        service.onStatusChange = { [weak registrar] in registrar?.settingsPaneDidChange(moduleName) }
        registrar.onStart { service.start(timerInterval: timerInterval) }
        registrar.onStop { service.stop() }
        registrar.add(menuCommand: MenuCommand(title: menuCommandTitle) { service.updateNow() })
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Currency", symbol: "dollarsign.circle") {
            service.settingsFields()
        })
        return service
    }
}

/// `Settings.modules["Currency"]`. A missing or mistyped key takes its default.
struct CurrencyOptions: Codable, Equatable {
    /// Fetch new rates automatically (once a day). Default on.
    var enabled = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }

    static func read(_ settings: Settings) -> CurrencyOptions {
        settings.moduleSettings(CurrencyModule.moduleName, as: CurrencyOptions.self) ?? CurrencyOptions()
    }

    /// Writes `enabled` and keeps any other key a hand edit or a later build put next to it.
    static func setEnabled(_ enabled: Bool, in settings: inout Settings) {
        var object = settings.modules[CurrencyModule.moduleName]?.objectValue ?? [:]
        object["enabled"] = .bool(enabled)
        settings.modules[CurrencyModule.moduleName] = .object(object)
    }
}

/// The app's clock as CurrencyKit's, so tests move time through the registrar's clock.
struct RateClockAdapter: RateClock {
    let clock: any MonocleClock
    func now() -> Date { clock.now() }
}
