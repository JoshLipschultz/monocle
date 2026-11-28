import XCTest
import MonocleCore
@testable import MonocleActions

@MainActor
final class ActionsModuleTests: XCTestCase {
    /// The stub's contract: it can be registered and changes nothing. Replace this with real
    /// tests when the module is implemented (temporary folders and an injected storage root only).
    func testStubRegistersWithoutSideEffects() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("monocle-stub-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let storage = StorageRoot(url: root)
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.register(modules: [ActionsModule.self])
        XCTAssertEqual(registrar.registeredModules, ["Actions"])
        XCTAssertFalse(ActionsModule.isImplemented)
        XCTAssertTrue(registrar.providers.isEmpty)
        XCTAssertNil(registrar.ranker)
        XCTAssertNil(registrar.settingsPresenter)
        XCTAssertTrue(registrar.menuCommands.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "a stub must not write anything")
    }
}
