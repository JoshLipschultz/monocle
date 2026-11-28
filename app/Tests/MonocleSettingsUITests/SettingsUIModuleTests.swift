import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleSettingsUI

@MainActor
final class SettingsUIModuleTests: XCTestCase {
    /// The stub's contract: it can be registered and changes nothing. Replace this with real
    /// tests when the module is implemented. MonocleTestSupport has what they need:
    /// `TemporaryStorage`, `FixedClock`, `RecordingProviderHost` (for `provider.start(host:)`),
    /// `FixtureProvider` (neighbours in a `QueryPipeline`); `RecordingActionHost` is in MonocleCore.
    func testStubRegistersWithoutSideEffects() throws {
        let storage = TemporaryStorage.make("monocle-stub")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [SettingsUIModule.self])
        XCTAssertEqual(registrar.registeredModules, ["SettingsUI"])
        XCTAssertFalse(SettingsUIModule.isImplemented)
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertNil(registrar.ranker)
        XCTAssertNil(registrar.settingsPresenter)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertTrue(registrar.settingsPanes.isEmpty)
        // Starting and stopping an app that holds only this stub does nothing either.
        registrar.startAll(host: RecordingProviderHost(storage: storage))
        registrar.stopAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storage.url.path), [], "a stub must not write anything")
    }
}
