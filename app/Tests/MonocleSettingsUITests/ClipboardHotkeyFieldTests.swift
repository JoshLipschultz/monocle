import AppKit
import XCTest
import MonocleCore
import MonocleUI
import MonocleTestSupport
@testable import MonocleSettingsUI

/// The Clipboard History shortcut's field (a module `.hotkey` field) and the two recorders'
/// refusal of each other's chord.
@MainActor
final class ClipboardHotkeyFieldTests: XCTestCase {
    private let clip = HotkeyChord.controlOptionCommandV
    private static let vKey = 9

    /// A `.hotkey` field over the store, as the clipboard module makes it.
    private func page(_ store: SettingsStore, hotkey: FakeHotkey, problem: String? = nil) -> ModuleFieldsModel {
        var services = ModuleFieldServices.inert
        services.hotkey = { hotkey }
        services.keyName = KeyNames.usANSI
        return ModuleFieldsModel(services: services) {
            [SettingsField(id: "hotkey", label: "Keyboard shortcut", help: problem ?? "Opens Monocle in your clipboard history.",
                           kind: .hotkey,
                           refuse: { $0 == store.settings.hotkey ? "That shortcut opens the launcher. Choose another one." : nil },
                           isProblem: problem != nil,
                           get: { store.settings.clipboardHotkey.flatMap { JSONValue(encoding: $0) } ?? .null },
                           set: { v in store.update { $0.clipboardHotkey = v == .null ? nil : v.decoded(as: HotkeyChord.self) } })]
        }
    }

    func testTheRecorderShowsTheDefaultRecordsClearsAndPausesTheShortcuts() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let hotkey = FakeHotkey()
        let model = page(store, hotkey: hotkey)
        let recorder = model.recorder("hotkey")
        XCTAssertTrue(model.recorder("hotkey") === recorder, "one recorder per field")
        XCTAssertEqual(recorder.chord, clip)
        XCTAssertEqual(recorder.displayText, "⌃⌥⌘V")
        XCTAssertTrue(recorder.showsClearButton, "a chord is set: the button removes it")

        recorder.beginRecording()
        XCTAssertEqual(hotkey.calls, ["suspend"], "every Monocle shortcut is paused while it listens")
        recorder.handleKey(keyCode: Self.vKey, modifiers: [.command, .shift])
        XCTAssertEqual(hotkey.calls, ["suspend", "resume"])
        XCTAssertEqual(store.settings.clipboardHotkey?.description, "Shift-Command-key 9")
        XCTAssertEqual(recorder.displayText, "⇧⌘V")

        recorder.clear()
        XCTAssertNil(store.settings.clipboardHotkey, "cleared: no shortcut")
        XCTAssertNil(recorder.chord)
        XCTAssertEqual(recorder.displayText, HotkeyRecorderControl.nonePlaceholder)
        XCTAssertFalse(recorder.showsClearButton, "nothing left to clear")

        // A hand edit reaches the recorder at the next read.
        store.update { $0.clipboardHotkey = .optionCommandSpace }
        model.sync()
        XCTAssertEqual(recorder.chord, .optionCommandSpace)
    }

    func testTheClipboardRecorderRefusesTheLaunchersChord() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let model = page(store, hotkey: FakeHotkey())
        let recorder = model.recorder("hotkey")
        recorder.beginRecording()
        recorder.handleKey(keyCode: Int(HotkeyChord.spaceKeyCode), modifiers: .option)
        XCTAssertEqual(model.recorderMessages["hotkey"], "That shortcut opens the launcher. Choose another one.")
        XCTAssertTrue(recorder.isRecording, "it keeps listening for another chord")
        XCTAssertEqual(store.settings.clipboardHotkey, clip, "nothing written")
        recorder.handleKey(keyCode: Int(HotkeyChord.spaceKeyCode), modifiers: [.option, .command])
        XCTAssertNil(model.recorderMessages["hotkey"])
        XCTAssertEqual(store.settings.clipboardHotkey, .optionCommandSpace)
    }

    func testTheGeneralRecorderRefusesTheClipboardChord() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let hotkey = FakeHotkey()
        hotkey.clipboardHotkeyChord = clip
        let model = GeneralPaneModel(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(),
                                                     launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, themePreview: { _ in nil }))
        model.recorder.beginRecording()
        model.recorder.handleKey(keyCode: Self.vKey, modifiers: [.control, .option, .command])
        XCTAssertEqual(model.hotkeyNote, GeneralPaneModel.clipboardChordMessage)
        XCTAssertTrue(model.hotkeyNoteIsProblem)
        XCTAssertEqual(store.settings.hotkey, .optionSpace, "the launcher's chord is not changed")
        XCTAssertTrue(model.recorder.isRecording)

        // Cleared, the chord is free.
        store.update { $0.clipboardHotkey = nil }
        hotkey.clipboardHotkeyChord = nil
        model.recorder.handleKey(keyCode: Self.vKey, modifiers: [.control, .option, .command])
        XCTAssertEqual(store.settings.hotkey, clip)
    }

    /// Nothing registered (history off, or another app holds ⌃⌥⌘V): the saved chord is still
    /// the Clipboard History one, so the launcher's recorder still refuses it.
    func testTheGeneralRecorderRefusesTheSavedClipboardChordWhileNothingIsRegistered() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let hotkey = FakeHotkey()
        hotkey.clipboardHotkeyChord = nil          // history off, or the registration failed
        hotkey.clipboardHotkeyProblem = "⌃⌥⌘V is in use by another app or by macOS. Choose another shortcut."
        XCTAssertEqual(store.settings.clipboardHotkey, clip, "the default is saved")
        let model = GeneralPaneModel(services: .init(store: store, hotkey: hotkey, themes: NamesOnlyCatalog(),
                                                     launchAtLogin: FakeLogin(), keyName: KeyNames.usANSI, themePreview: { _ in nil }))
        model.recorder.beginRecording()
        model.recorder.handleKey(keyCode: Self.vKey, modifiers: [.control, .option, .command])
        XCTAssertEqual(model.hotkeyNote, GeneralPaneModel.clipboardChordMessage)
        XCTAssertEqual(store.settings.hotkey, .optionSpace, "the two settings never become equal")
        XCTAssertNotEqual(store.settings.hotkey, store.settings.clipboardHotkey)

        // A chord saved by hand is refused the same way.
        store.update { $0.clipboardHotkey = .optionCommandSpace }
        model.recorder.handleKey(keyCode: Int(HotkeyChord.spaceKeyCode), modifiers: [.option, .command])
        XCTAssertEqual(model.hotkeyNote, GeneralPaneModel.clipboardChordMessage)
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        model.recorder.cancelRecording()
    }

    func testTheGeneralRecordersClearStillPutsTheDefaultBack() {
        let recorder = HotkeyRecorderControl(chord: .optionCommandSpace, keyName: KeyNames.usANSI)
        var committed: [HotkeyChord] = []
        var cleared = 0
        recorder.onCommit = { committed.append($0) }
        recorder.onClear = { cleared += 1 }
        recorder.clear()
        XCTAssertEqual(committed, [.optionSpace])
        XCTAssertEqual(cleared, 0)
        XCTAssertFalse(recorder.showsClearButton)
    }

    func testAProblemIsDrawnRed() throws {
        let (storage, store) = makeStore()
        defer { TemporaryStorage.remove(storage) }
        let model = page(store, hotkey: FakeHotkey(), problem: "⌃⌥⌘V is in use by another app or by macOS. Choose another shortcut.")
        let field = try XCTUnwrap(model.field("hotkey"))
        XCTAssertTrue(field.isProblem)
        XCTAssertEqual(model.groups.count, 1, "in the page's shared section, with the other rows")
    }
}
