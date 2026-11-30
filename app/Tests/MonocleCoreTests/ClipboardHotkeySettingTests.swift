import XCTest
@testable import MonocleCore

/// `Settings.clipboardHotkey`: absent means the default, "none" means cleared, otherwise a chord.
@MainActor
final class ClipboardHotkeySettingTests: XCTestCase {
    private func decode(_ json: String) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(json.utf8))
    }

    private func encoded(_ s: Settings) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
    }

    func testTheDefaultIsControlOptionCommandVAndIsNotWritten() throws {
        XCTAssertEqual(Settings.defaultClipboardHotkey, .controlOptionCommandV)
        XCTAssertEqual(HotkeyChord.controlOptionCommandV.keyCode, 9, "the V key")
        XCTAssertEqual(HotkeyChord.controlOptionCommandV.modifiers, HotkeyChord.control | HotkeyChord.option | HotkeyChord.command)
        XCTAssertEqual(HotkeyChord.controlOptionCommandV.description, "Control-Option-Command-key 9")
        XCTAssertNotEqual(Settings.defaultClipboardHotkey, Settings().hotkey, "never the launcher's default")
        XCTAssertEqual(Settings().clipboardHotkey, .controlOptionCommandV)
        XCTAssertNil(try encoded(Settings())["clipboardHotkey"], "a file that never set it does not mention it")
        let old = try decode(#"{"hotkey":{"keyCode":49,"modifiers":2048}}"#)
        XCTAssertEqual(old.clipboardHotkey, .controlOptionCommandV)
        XCTAssertEqual(old.problems, [])
    }

    func testAChordAndNoneRoundTrip() throws {
        var s = Settings()
        let chord = try HotkeyChord.validated(keyCode: 9, modifiers: Int(HotkeyChord.command | HotkeyChord.shift)).get()
        s.clipboardHotkey = chord
        XCTAssertNotEqual(s, Settings(), "equality sees the new key, so observers hear the change")
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.clipboardHotkey, chord)
        XCTAssertEqual(back, s)

        s.clipboardHotkey = nil
        XCTAssertEqual(try encoded(s)["clipboardHotkey"] as? String, "none")
        let cleared = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s))
        XCTAssertNil(cleared.clipboardHotkey)
        XCTAssertEqual(cleared.problems, [])

        // Setting the default explicitly is kept as a choice (written), but reads the same.
        s.clipboardHotkey = .controlOptionCommandV
        XCTAssertNotNil(try encoded(s)["clipboardHotkey"])
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(s)).clipboardHotkey, .controlOptionCommandV)
    }

    func testABadValueTakesTheDefaultAndSaysSo() throws {
        for json in [#"{"clipboardHotkey":"off please"}"#, #"{"clipboardHotkey":{"keyCode":9,"modifiers":0}}"#,
                     #"{"clipboardHotkey":12}"#] {
            let s = try decode(json)
            XCTAssertEqual(s.clipboardHotkey, .controlOptionCommandV, json)
            XCTAssertEqual(s.problems.count, 1, json)
            XCTAssertTrue(s.problems[0].hasPrefix("clipboardHotkey:"), s.problems[0])
        }
        XCTAssertNil(try decode(#"{"clipboardHotkey":"NONE"}"#).clipboardHotkey, "case does not matter")
    }

    func testTheStoreRemembersItAcrossLaunches() throws {
        let storage = StorageRoot(url: makeTempDir())
        defer { try? FileManager.default.removeItem(at: storage.url) }
        let store = SettingsStore(storage: storage)
        store.update { $0.clipboardHotkey = nil }
        XCTAssertNil(SettingsStore(storage: storage).settings.clipboardHotkey)
        store.update { $0.clipboardHotkey = .optionCommandSpace }
        XCTAssertEqual(SettingsStore(storage: storage).settings.clipboardHotkey, .optionCommandSpace)
    }
}
