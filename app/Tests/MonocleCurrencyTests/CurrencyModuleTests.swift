import XCTest
import Synchronization
import MonocleCore
import MonocleTestSupport
import CurrencyKit
@testable import MonocleCurrency

/// A clock tests can move. `FixedClock` cannot change after it is handed to the registrar.
final class MovableClock: MonocleClock, Sendable {
    private let date: Mutex<Date>
    init(_ date: Date) { self.date = Mutex(date) }
    func now() -> Date { date.withLock { $0 } }
    func set(_ new: Date) { date.withLock { $0 = new } }
    func advance(days: Double) { date.withLock { $0 = $0.addingTimeInterval(days * 86_400) } }
}

/// The only transport tests use: scripted answers, never the network.
final class FakeTransport: RateTransport, Sendable {
    struct Failure: Error {}
    private struct State {
        var urls: [URL] = []
        var answers: [Result<Data, Failure>] = []
        var fallback: Result<Data, Failure>
    }
    private let state: Mutex<State>

    init(_ json: String) { state = Mutex(State(fallback: .success(Data(json.utf8)))) }

    var urls: [URL] { state.withLock { $0.urls } }
    var callCount: Int { urls.count }
    /// Every later request gets this answer.
    func answer(_ json: String) { state.withLock { $0.fallback = .success(Data(json.utf8)) } }
    func fail() { state.withLock { $0.fallback = .failure(Failure()) } }

    func fetch(_ url: URL) async throws -> Data {
        try state.withLock { state -> Result<Data, Failure> in
            state.urls.append(url)
            return state.answers.isEmpty ? state.fallback : state.answers.removeFirst()
        }.get()
    }
}

/// Fixture JSON in the documented "latest rates" shape. Hand-written: not a captured response.
enum Fixture {
    static func rates(date: String, usd: String = "1.08") -> String {
        #"{"amount":1.0,"base":"EUR","date":"\#(date)","rates":{"USD":\#(usd),"GBP":0.85,"JPY":163.42,"CHF":0.94}}"#
    }
    /// 2026-11-28 10:00 UTC, a Saturday; the newest rates are Friday's.
    static let now = Date(timeIntervalSince1970: TimeInterval(RateDate("2026-11-28")!.daysSinceEpoch) * 86_400 + 36_000)
    static let friday = "2026-11-27"
}

@MainActor
final class CurrencyModuleTests: XCTestCase {
    private var storage: StorageRoot!
    private var clock: MovableClock!
    private var transport: FakeTransport!

    override func setUp() async throws {
        storage = TemporaryStorage.make("monocle-currency")
        clock = MovableClock(Fixture.now)
        transport = FakeTransport(Fixture.rates(date: Fixture.friday))
    }

    override func tearDown() async throws {
        TemporaryStorage.remove(storage)
    }

    private var cacheFile: URL { storage.moduleDirectory("Currency").appendingPathComponent("rates-v1.json") }

    /// A fresh "launch" on the test's storage: new settings store, new registrar, fake transport.
    private func launch(start: Bool = true, timerInterval: TimeInterval? = nil) async -> (ModuleRegistrar, CurrencyRatesService) {
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: clock)
        let service = CurrencyModule.install(in: registrar, transport: transport, timerInterval: timerInterval,
                                             locale: Locale(identifier: "en_US"))
        if start {
            registrar.startAll(host: RecordingProviderHost(storage: storage))
            await settle(service)
        }
        return (registrar, service)
    }

    /// Waits for the background work the service scheduled last (load, then maybe a fetch).
    private func settle(_ service: CurrencyRatesService) async {
        _ = await service.lastScheduledRefresh?.value
    }

    private func setEnabled(_ enabled: Bool) {
        let store = SettingsStore(storage: storage)
        store.update { CurrencyOptions.setEnabled(enabled, in: &$0) }
    }

    // MARK: Registration

    /// The public entry point, which holds the real transport: registered, never started.
    func testRegisterOnlyRegistersAndTouchesNothing() throws {
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: clock)
        registrar.register(modules: [CurrencyModule.self])
        XCTAssertEqual(registrar.registeredModules, ["Currency"])
        XCTAssertTrue(CurrencyModule.isImplemented)
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertNil(registrar.ranker)
        XCTAssertEqual(registrar.menuCommands.map(\.title), ["Update Exchange Rates"])
        XCTAssertNil(registrar.menuCommands[0].isChecked, "a command, not a switch")
        XCTAssertEqual(registrar.settingsPanes.map(\.id), ["Currency"])
        XCTAssertEqual(registrar.settingsPanes[0].title, "Currency")

        let rates = try XCTUnwrap(registrar.service(CurrencyRateSource.self))
        let status = try XCTUnwrap(registrar.service(CurrencyRatesStatusSource.self))
        XCTAssertTrue(rates === status)
        XCTAssertNil(rates.rate(from: "EUR", to: "USD"), "nothing is loaded inside register")
        XCTAssertNil(rates.ratesDate)
        XCTAssertEqual(rates.knownCurrencies, [])
        XCTAssertFalse(status.ratesStatus.isAvailable)
        XCTAssertEqual(status.ratesStatus.summary, "No exchange rates yet")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "register must not write anything")
    }

    // MARK: Start-up

    func testStartFetchesOnceAndCachesUnderTheModuleDirectory() async throws {
        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        let url = try XCTUnwrap(transport.urls.first)
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "api.frankfurter.dev")
        XCTAssertEqual(url.query, "base=EUR")

        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheFile.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.moduleDirectory("Currency").path), ["rates-v1.json"])

        let rates = try XCTUnwrap(registrar.service(CurrencyRateSource.self))
        XCTAssertEqual(try XCTUnwrap(rates.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(rates.rate(from: "USD", to: "EUR")), 1 / 1.08, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(rates.rate(from: "GBP", to: "JPY")), 163.42 / 0.85, accuracy: 1e-9)
        XCTAssertEqual(rates.rate(from: "usd", to: "USD"), 1)
        XCTAssertNil(rates.rate(from: "EUR", to: "XXX"))
        XCTAssertNil(rates.rate(from: "", to: "USD"))
        XCTAssertEqual(rates.knownCurrencies, ["CHF", "EUR", "GBP", "JPY", "USD"])
        XCTAssertEqual(service.lastOutcome, .refreshed(ratesDate: RateDate(Fixture.friday)!, changed: true, persisted: true))
    }

    func testRatesDateIsNoonUTCOfTheRatesDay() async throws {
        let (_, service) = await launch()
        let date = try XCTUnwrap(service.ratesDate)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let parts = utc.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        XCTAssertEqual([parts.year, parts.month, parts.day, parts.hour, parts.minute], [2026, 11, 27, 12, 0])
        // The same calendar day far west and far east of Greenwich.
        for zone in ["Pacific/Honolulu", "Asia/Tokyo", "America/Los_Angeles"] {
            var local = Calendar(identifier: .gregorian)
            local.timeZone = TimeZone(identifier: zone)!
            XCTAssertEqual(local.component(.day, from: date), 27, zone)
        }
    }

    func testAtMostOneFetchPerDay() async {
        let (_, service) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        for _ in 0..<5 { _ = await service.tick().value }
        clock.advance(days: 0.5)   // 22:00 UTC, same day
        let sameDay = await service.tick().value
        XCTAssertEqual(sameDay, .notDue)
        XCTAssertEqual(transport.callCount, 1, "ticks on the day of a successful fetch cost no request")

        clock.advance(days: 1)
        let nextDay = await service.tick().value
        XCTAssertEqual(nextDay, .refreshed(ratesDate: RateDate(Fixture.friday)!, changed: false, persisted: true))
        XCTAssertEqual(transport.callCount, 2, "one request on the next UTC day, even though the rates did not change")
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 2)
    }

    func testRelaunchOnTheSameDayUsesTheCacheAndDoesNotFetch() async throws {
        _ = await launch()
        XCTAssertEqual(transport.callCount, 1)

        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 1, "the cache remembers today's fetch across a relaunch")
        let rates = try XCTUnwrap(registrar.service(CurrencyRateSource.self))
        XCTAssertEqual(try XCTUnwrap(rates.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
        XCTAssertEqual(rates.knownCurrencies.count, 5)
        XCTAssertEqual(service.ratesStatus.lastFetchDay, "2026-11-28")
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Last checked Nov 28, 2026")
    }

    func testOfflineRelaunchStillConverts() async throws {
        _ = await launch()
        transport.fail()
        clock.advance(days: 2)
        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 2)
        let rates = try XCTUnwrap(registrar.service(CurrencyRateSource.self))
        XCTAssertEqual(try XCTUnwrap(rates.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Could not reach the exchange-rate service")
        XCTAssertEqual(service.ratesStatus.summary, "Rates from Nov 27, 2026, 3 days old")
    }

    // MARK: The setting

    func testDisabledNeverFetchesOnItsOwn() async throws {
        setEnabled(false)
        let (registrar, service) = await launch()
        XCTAssertFalse(service.automaticUpdatesEnabled)
        let ticked = await service.tick().value
        XCTAssertNil(ticked)
        clock.advance(days: 3)
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 0, "currency.enabled is off: no request at start or on the timer")
        XCTAssertNil(registrar.service(CurrencyRateSource.self)?.rate(from: "EUR", to: "USD"))
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Automatic updates are off")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheFile.path))
    }

    func testDisabledStillAnswersFromTheCache() async throws {
        _ = await launch()
        setEnabled(false)
        clock.advance(days: 1)
        let (registrar, _) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        XCTAssertEqual(try XCTUnwrap(registrar.service(CurrencyRateSource.self)?.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
    }

    func testDefaultIsOnAndBadValuesFallBackToOn() throws {
        XCTAssertTrue(CurrencyOptions.read(Settings()).enabled)
        var settings = Settings()
        settings.modules["Currency"] = ["enabled": "yes please", "note": "kept"]
        XCTAssertTrue(CurrencyOptions.read(settings).enabled, "a mistyped value takes the default")
        settings.modules["Currency"] = "nonsense"
        XCTAssertTrue(CurrencyOptions.read(settings).enabled)
        settings.modules["Currency"] = ["enabled": false, "note": "kept"]
        XCTAssertFalse(CurrencyOptions.read(settings).enabled)
        CurrencyOptions.setEnabled(true, in: &settings)
        XCTAssertEqual(settings.modules["Currency"], ["enabled": true, "note": "kept"], "other keys survive a write")
    }

    func testSwitchingTheSettingOnFetchesAndIsSaved() async throws {
        setEnabled(false)
        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 0)
        var changes = 0
        service.onChange = { changes += 1 }

        // Through the settings page's toggle, as the settings window would.
        let toggle = try XCTUnwrap(registrar.settingsPanes[0].fields().first { $0.id == "enabled" })
        XCTAssertEqual(toggle.kind, .toggle)
        XCTAssertEqual(toggle.get(), .bool(false))
        toggle.set(.bool(true))
        await settle(service)
        XCTAssertEqual(toggle.get(), .bool(true))
        XCTAssertEqual(transport.callCount, 1, "switching it on catches up at once")
        XCTAssertGreaterThan(changes, 0)
        XCTAssertEqual(SettingsStore(storage: storage).settings.modules["Currency"], ["enabled": true], "saved to settings.json")

        // Off again: nothing more, even days later.
        toggle.set(.bool(false))
        clock.advance(days: 2)
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 1)
        XCTAssertFalse(CurrencyOptions.read(SettingsStore(storage: storage).settings).enabled)
    }

    func testAChangeOfTheSettingIsHonouredAtTheNextTick() async throws {
        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        registrar.settings.update { CurrencyOptions.setEnabled(false, in: &$0) }
        clock.advance(days: 1)
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 1, "the setting is read when a refresh is due, not at registration")
    }

    // MARK: Failures

    func testAFailedFetchKeepsTheOldRatesAndIsNotRetriedAtOnce() async throws {
        let (_, service) = await launch()
        clock.advance(days: 1)
        transport.fail()
        let failed = await service.tick().value
        guard case .failed(.transport) = failed else { return XCTFail("expected a transport failure, got \(String(describing: failed))") }
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Could not reach the exchange-rate service")

        // The hourly check right after a failure costs nothing; an hour later it tries again.
        let throttled = await service.tick().value
        XCTAssertEqual(throttled, .throttled)
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Could not reach the exchange-rate service", "a skipped check does not hide the failure")
        clock.advance(days: 1.0 / 24 + 0.001)
        transport.answer(Fixture.rates(date: "2026-11-30", usd: "1.10"))
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 3)
        XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.10, accuracy: 1e-12)
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Updated to the rates from Nov 30, 2026")
    }

    func testAnUnusableAnswerIsRejected() async throws {
        let (_, service) = await launch()
        clock.advance(days: 1)
        for junk in ["<html>busy</html>", #"{"base":"USD","date":"2026-11-28","rates":{"EUR":0.9}}"#,
                     #"{"base":"EUR","date":"2031-01-01","rates":{"USD":9}}"#, ""] {
            transport.answer(junk)
            service.updateNow()
            await settle(service)
            XCTAssertEqual(service.ratesStatus.lastUpdate, "The exchange-rate service sent an answer Monocle could not use")
            XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
            XCTAssertEqual(service.ratesStatus.ratesDay, Fixture.friday)
        }
    }

    func testFirstLaunchOfflineHasNoRatesAndSaysSo() async throws {
        transport.fail()
        let (_, service) = await launch()
        XCTAssertNil(service.rate(from: "EUR", to: "USD"))
        XCTAssertNil(service.ratesDate)
        XCTAssertEqual(service.knownCurrencies, [])
        XCTAssertEqual(service.ratesStatus.summary, "No exchange rates yet")
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Could not reach the exchange-rate service")
        XCTAssertFalse(service.ratesStatus.isStale)
    }

    // MARK: Status and staleness

    func testAgeAndStaleness() async throws {
        let (_, service) = await launch()
        var status = service.ratesStatus
        XCTAssertEqual(status.ratesDay, "2026-11-27")
        XCTAssertEqual(status.ageInDays, 1)
        XCTAssertFalse(status.isStale)
        XCTAssertFalse(status.isUpdating)
        XCTAssertTrue(status.automaticUpdates)
        XCTAssertEqual(status.lastFetchDay, "2026-11-28")
        XCTAssertEqual(status.summary, "Rates from Nov 27, 2026, 1 day old")
        XCTAssertEqual(status.lastUpdate, "Updated to the rates from Nov 27, 2026")

        clock.advance(days: 3)      // Tuesday: four days old, a long weekend, not stale yet
        status = service.ratesStatus
        XCTAssertEqual(status.ageInDays, 4)
        XCTAssertFalse(status.isStale)

        clock.advance(days: 1)      // read without any refresh: the age follows the clock
        status = service.ratesStatus
        XCTAssertEqual(status.ageInDays, 5)
        XCTAssertTrue(status.isStale)
        XCTAssertEqual(status.summary, "Rates from Nov 27, 2026, 5 days old (may be out of date)")

        transport.answer(Fixture.rates(date: "2026-12-03"))
        _ = await service.tick().value
        status = service.ratesStatus
        XCTAssertEqual(status.ageInDays, 0)
        XCTAssertFalse(status.isStale)
        XCTAssertEqual(status.summary, "Rates from Dec 3, 2026")
    }

    func testOnChangeFiresWhenAnUpdateStartsAndEnds() async throws {
        let (_, service) = await launch()
        var updatingSeen: [Bool] = []
        service.onChange = { updatingSeen.append(service.ratesStatus.isUpdating) }
        service.updateNow()
        await settle(service)
        XCTAssertEqual(updatingSeen.first, true, "the listener hears the start")
        XCTAssertEqual(updatingSeen.last, false, "and the end")
    }

    // MARK: Menu command and settings page

    func testMenuCommandFetchesEvenWhenTodayWasFetchedOrUpdatesAreOff() async throws {
        let (registrar, service) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        let command = try XCTUnwrap(registrar.menuCommands.first { $0.title == "Update Exchange Rates" })

        transport.answer(Fixture.rates(date: "2026-11-28", usd: "1.25"))
        command.run()
        XCTAssertEqual(transport.callCount, 1, "the command returns at once; the fetch is in the background")
        await settle(service)
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.25, accuracy: 1e-12)

        command.run()
        await settle(service)
        XCTAssertEqual(transport.callCount, 3)
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Already up to date")

        registrar.settings.update { CurrencyOptions.setEnabled(false, in: &$0) }
        command.run()
        await settle(service)
        XCTAssertEqual(transport.callCount, 4, "an explicit request is honoured with automatic updates off")
    }

    func testMenuCommandBeforeAnythingLoadedLoadsFirst() async throws {
        _ = await launch()                                     // leaves a cache fetched today
        let (registrar, service) = await launch(start: false)   // a second launch, not started
        registrar.menuCommands[0].run()
        await settle(service)
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(service.knownCurrencies.count, 5)
        // Starting afterwards still installs the timer and the settings observer.
        service.start(timerInterval: 900)
        XCTAssertTrue(service.isTimerScheduled)
        service.stop()
        XCTAssertFalse(service.isTimerScheduled)
    }

    func testAFailedStartIsRetriedWithinTheHourAfterTheWait() async throws {
        transport.fail()
        let (_, service) = await launch()
        XCTAssertEqual(transport.callCount, 1)
        transport.answer(Fixture.rates(date: Fixture.friday))
        XCTAssertLessThan(CurrencyModule.checkInterval, service.store.configuration.retryInterval,
                          "checks must be more frequent than the retry wait, or a retry slips a whole extra interval")
        clock.set(Fixture.now.addingTimeInterval(59 * 60))
        let early = await service.tick().value
        XCTAssertEqual(early, .throttled)
        XCTAssertEqual(transport.callCount, 1)
        clock.set(Fixture.now.addingTimeInterval(61 * 60))
        _ = await service.tick().value
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12)
    }

    func testSettingsPage() async throws {
        let (registrar, service) = await launch()
        let pane = try XCTUnwrap(registrar.settingsPanes.first)
        XCTAssertEqual(pane.symbol, "dollarsign.circle")
        let fields = pane.fields()
        XCTAssertEqual(fields.map(\.id), ["enabled", "rates", "lastUpdate", "update"])
        XCTAssertEqual(fields[0].label, "Update exchange rates automatically")
        XCTAssertTrue(fields[0].help.contains("api.frankfurter.dev"), "the page says where the request goes")
        XCTAssertEqual(fields[1].kind, .info)
        // Each fact once: the label is not repeated inside its own value.
        XCTAssertEqual(fields.map(\.label), ["Update exchange rates automatically", "Rates", "Last checked", "Update Now"])
        XCTAssertEqual(fields[1].get(), .string("Nov 27, 2026 (1 day old)"))
        XCTAssertEqual(fields[2].get(), .string("New rates received"))
        // The standalone status keeps its full sentences.
        XCTAssertEqual(service.ratesStatus.summary, "Rates from Nov 27, 2026, 1 day old")
        XCTAssertEqual(service.ratesStatus.lastUpdate, "Updated to the rates from Nov 27, 2026")
        XCTAssertEqual(fields[3].kind, .button(title: "Update Now"))

        fields[3].set(.null)
        await settle(service)
        XCTAssertEqual(transport.callCount, 2)
        XCTAssertEqual(pane.fields()[2].get(), .string("Already up to date"))
    }

    // MARK: Timer and stop

    func testTimerRunsBetweenStartAndStopOnly() async throws {
        let (registrar, service) = await launch(start: false, timerInterval: 3600)
        XCTAssertFalse(service.isTimerScheduled, "no timer inside register")
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        XCTAssertTrue(service.isTimerScheduled)
        await settle(service)
        XCTAssertEqual(transport.callCount, 1)

        registrar.stopAll()
        XCTAssertFalse(service.isTimerScheduled)
        clock.advance(days: 2)
        let afterStop = await service.tick().value
        XCTAssertNil(afterStop)
        registrar.settings.update { CurrencyOptions.setEnabled(false, in: &$0) }
        registrar.settings.update { CurrencyOptions.setEnabled(true, in: &$0) }
        await settle(service)
        XCTAssertEqual(transport.callCount, 1, "nothing is fetched after stop")
        XCTAssertEqual(try XCTUnwrap(service.rate(from: "EUR", to: "USD")), 1.08, accuracy: 1e-12, "rates keep answering")
    }

    func testStartTwiceDoesNotFetchTwice() async throws {
        let (_, service) = await launch()
        await service.start().value
        XCTAssertEqual(transport.callCount, 1)
    }
}
