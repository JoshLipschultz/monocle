import Foundation
import MonocleCore
import CalcKit

/// Quick maths (SPEC 10): type a sum, a percentage, a unit or currency conversion, and the answer
/// is the first row in the same frame. Return copies it. The parsing and arithmetic are CalcKit's
/// (a hand-written parser that never fails on half-typed text); this module turns its result into
/// a row and three actions.
///
/// What is registered:
/// - `CalcProvider` (id "calc"): answers from the synchronous `query(_:into:)` only, with one
///   `.calculation` row pinned at `PinLevel.answer`. It claims the exclusive "=" keyword
///   ("=pi", "=42": maths only, even for input that is not maths by itself).
/// - the actions of `.calculation`, a kind this module owns: Copy Result (the default),
///   Copy Number and Continue Calculating (`CalcActions`).
/// - a settings page with the on/off switch (`Settings.modules["Calc"]`, see `Options`).
///
/// Currency ("100 usd in eur") works through `registrar.service(CurrencyRateSource.self)`, looked
/// up on each maths query and never inside `register`, so the order of the modules does not
/// matter. Without the service, or without a rate, there is simply no row.
///
/// It also publishes `CalcService` (design/WAVE6.md "instant-calculate"): Instant Send asks it once
/// when text is held, and shows the answer in the header with a copy row.
///
/// Nothing is stored on disk and nothing runs in the background.
public enum CalcModule: MonocleModule {
    public static let moduleName = "Calc"
    public static let isImplemented = true

    /// `Settings.modules["Calc"]`. Decoding is tolerant: a missing or mistyped key takes its default.
    public struct Options: Codable, Equatable, Sendable {
        /// false: no answer rows, and "=" is an ordinary character again.
        public var enabled = true

        public init(enabled: Bool = true) { self.enabled = enabled }

        public init(from decoder: any Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            enabled = (try? c?.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        }

        static func current(_ settings: Settings) -> Options {
            settings.moduleSettings(CalcModule.moduleName, as: Options.self) ?? Options()
        }
    }

    public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, format: NumberFormat(locale: .current))
    }

    /// The same with the number format injected (tests; `register(in:)` takes it from the region settings).
    @MainActor
    static func register(in registrar: ModuleRegistrar, format: NumberFormat, locale: Locale = .current,
                         defaultCurrency: String? = nil) {
        let provider = CalcProvider(format: format, locale: locale, defaultCurrency: defaultCurrency) { [weak registrar] in
            registrar?.service(CurrencyRateSource.self)
        }
        registrar.add(provider: provider)
        registrar.add(actions: CalcActions(provider: provider), for: [.calculation])
        // For the web searches: no fallback search under text that is maths (answered yet or not).
        registrar.provide(MathsDetecting.self, provider)
        // For Instant Send: the answer for held text, asked once per hold (design/WAVE6.md).
        registrar.provide(CalcService.self, provider)

        // The provider reads the switch once in `start(host:)`; this keeps it current afterwards.
        registrar.settings.observe { [weak provider] _, new in
            provider?.setEnabled(Options.current(new).enabled)
        }

        let store = registrar.settings
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Calculator", symbol: "equal.square") { [weak registrar] in
            [SettingsField(id: "enabled", label: "Show calculations in results",
                           help: "Type a sum or a conversion such as “5 km in miles”. Start with = to calculate only.",
                           kind: .toggle,
                           get: { .bool(Options.current(store.settings).enabled) },
                           set: { value in
                               var options = Options.current(store.settings)
                               options.enabled = value.boolValue ?? true
                               store.update { $0.setModuleSettings(moduleName, options) }
                           }),
             SettingsField(id: "format", label: "Number format",
                           help: "Follows the region settings of this Mac.", kind: .info,
                           get: { .string(sampleNumber(in: format)) }),
             SettingsField(id: "currency", label: "Currencies", kind: .info,
                           get: { .string(currencyLine(registrar?.service(CurrencyRateSource.self))) })]
        })
    }

    /// "1,234.5" written in `format`, to show how answers will look.
    static func sampleNumber(in format: NumberFormat) -> String {
        // Typed with the format's own decimal separator and no grouping, so it reads as 1234.5 everywhere.
        Calculator(format: format, rates: nil).evaluate("=1234\(format.decimalSeparator)5")?.display ?? "1234.5"
    }

    @MainActor
    static func currencyLine(_ source: (any CurrencyRateSource)?) -> String {
        let count = source?.knownCurrencies.count ?? 0
        return count > 0
            ? "Available for \(count) currencies, at daily reference rates."
            : "Not available until exchange rates have been loaded."
    }
}
