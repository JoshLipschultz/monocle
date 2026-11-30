import AppKit
import Observation
import SwiftUI
import MonocleCore
import MonocleUI

/// The General tab's state: the shortcut, the theme and panel material, the list, Instant Send,
/// and open at login. Every change is written through the `SettingsStore` at once; the app
/// observes the store and re-registers the hotkey, switches theme and resizes the list by itself.
@MainActor
@Observable
final class GeneralPaneModel {
    struct Services {
        var store: SettingsStore
        var hotkey: (any HotkeyStatusSource)?
        var themes: (any ThemeCatalog)?
        var launchAtLogin: any LaunchAtLoginService
        var keyName: (Int) -> String
        /// The first launch: the line under the recorder says which shortcut opens the launcher.
        var showsWelcome = false
        /// A thumbnail of the launcher in the named theme, or nil when only names are known.
        var themePreview: (String) -> CGImage?
    }

    static let hotkeyHelp = "Click to record a new shortcut."
    static let clipboardChordMessage = "That shortcut opens Clipboard History. Choose another one."

    /// The first thing a new user needs to know (see `Services.showsWelcome`).
    static func welcomeLine(shortcut: String) -> String {
        "Press \(shortcut) anywhere to open Monocle. Click the shortcut to choose another."
    }

    static func unavailableMessage(_ chord: String, kept: String) -> String {
        "\(chord) is in use by another app or by macOS. Monocle still opens with \(kept)."
    }

    static let materialDetail = "Used by the System themes."
    static let rowShortcutsDetail = "⌘1 to ⌘9 open a result whether or not the hints show."
    static let instantSendTitle = "Read selected text in other apps"
    static let instantSendFootnote = "Needs the Accessibility permission. Monocle reads the selection only while you hold the shortcut and keeps nothing after the panel closes."

    static func instantSendIntro(shortcut: String) -> String {
        "Select files in Finder or text in any app, then press and hold \(shortcut) to open, move or search for it. A short press opens Monocle as usual."
    }

    @ObservationIgnored let services: Services
    @ObservationIgnored let recorder: HotkeyRecorderControl
    @ObservationIgnored private var observation: SettingsStore.Observation?
    /// The chord last written by the recorder, until the app has accepted or reverted it.
    @ObservationIgnored private var pendingChord: HotkeyChord?
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]

    private(set) var shortcut = ""
    private(set) var hotkeyNote = ""
    private(set) var hotkeyNoteIsProblem = false
    private(set) var themeNames: [String] = []
    private(set) var themeName = ""
    private(set) var visibleRows = 9
    private(set) var material = ExtraSettings.defaultPanelMaterial
    private(set) var showRowShortcuts = false
    private(set) var instantSendText = false
    private(set) var keepInput = KeepInputSetting.standard
    private(set) var showRecentItems = true
    private(set) var opensAtLogin = false
    private(set) var canChangeLogin = true
    private(set) var loginNote = ""
    private(set) var loginNoteIsProblem = false

    init(services: Services) {
        self.services = services
        recorder = HotkeyRecorderControl(chord: services.store.settings.hotkey, keyName: services.keyName)
        recorder.onRecordingChange = { [weak self] recording in self?.recordingChanged(recording) }
        recorder.onCommit = { [weak self] chord in self?.commit(chord) }
        recorder.onMessage = { [weak self] message in self?.showHotkeyMessage(message, isProblem: message != nil) }
        // The two Monocle shortcuts may not share a chord: the Clipboard History one as saved
        // (also while the history is off or another app holds it, so nothing is registered) and
        // as it works now.
        let hotkey = services.hotkey
        let store = services.store
        recorder.refuse = { chord in
            chord == store.settings.clipboardHotkey || chord == hotkey?.clipboardHotkeyChord
                ? GeneralPaneModel.clipboardChordMessage : nil
        }
        refresh()
        showHotkeyMessage(nil, isProblem: false)
        refreshLogin(error: nil)
    }

    /// The material applies to the System themes only; for the others the choice is shown but off.
    var materialApplies: Bool { ExtraSettings.isSystemTheme(themeName) }

    /// Themes can be drawn (the app's catalog is a `ThemeStore`).
    var hasThumbnails: Bool { themeNames.contains { thumbnail($0) != nil } }

    func thumbnail(_ name: String) -> NSImage? {
        if let cached = thumbnails[name] { return cached }
        guard let image = services.themePreview(name) else { return nil }
        let picture = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        thumbnails[name] = picture
        return picture
    }

    // MARK: Following the store

    /// Starts following the store (the status menu and hand edits change it too).
    func activate() {
        guard observation == nil else { return }
        observation = services.store.observe { [weak self] old, new in self?.settingsChanged(from: old, to: new) }
        refresh()
        refreshLogin(error: nil)
    }

    func deactivate() {
        recorder.cancelRecording()
        observation?.cancel()
        observation = nil
    }

    func refresh() {
        let settings = services.store.settings
        if !recorder.isRecording { recorder.setChord(settings.hotkey) }
        shortcut = HotkeyRecorderModel.display(settings.hotkey, keyName: services.keyName)
        var names = services.themes?.themeNames ?? []
        // A theme named in settings.json that is not installed is still listed, so the page says what is saved.
        if !names.contains(where: { $0.caseInsensitiveCompare(settings.themeName) == .orderedSame }) { names.append(settings.themeName) }
        themeNames = ThemeGrid.ordered(names)
        themeName = names.first { $0.caseInsensitiveCompare(settings.themeName) == .orderedSame } ?? settings.themeName
        visibleRows = settings.visibleRowCount
        material = ExtraSettings.panelMaterial(in: settings)
        showRowShortcuts = ExtraSettings.showRowShortcuts(in: settings)
        instantSendText = ExtraSettings.instantSendText(in: settings)
        keepInput = settings.keepInput
        showRecentItems = settings.showRecentItems
        if !hotkeyNoteIsProblem { hotkeyNote = restingHotkeyNote }
    }

    private func settingsChanged(from old: MonocleCore.Settings, to new: MonocleCore.Settings) {
        // The app goes back to the previous chord when the new one cannot be registered, and
        // writes that back to the settings: that is the only way a pending chord changes again.
        if let pending = pendingChord, old.hotkey == pending, new.hotkey != pending {
            pendingChord = nil
            let name = HotkeyRecorderModel.display(pending, keyName: services.keyName)
            let kept = HotkeyRecorderModel.display(new.hotkey, keyName: services.keyName)
            showHotkeyMessage(GeneralPaneModel.unavailableMessage(name, kept: kept), isProblem: true)
        }
        refresh()
    }

    /// What the line under the recorder says when there is nothing to report.
    var restingHotkeyNote: String {
        guard services.showsWelcome else { return GeneralPaneModel.hotkeyHelp }
        return GeneralPaneModel.welcomeLine(shortcut: HotkeyRecorderModel.display(services.store.settings.hotkey, keyName: services.keyName))
    }

    func showHotkeyMessage(_ message: String?, isProblem: Bool) {
        hotkeyNote = message ?? restingHotkeyNote
        hotkeyNoteIsProblem = isProblem && message != nil
    }

    // MARK: Changes

    private func recordingChanged(_ recording: Bool) {
        // Without this, pressing the current chord would toggle the launcher instead of reaching the recorder.
        if recording { services.hotkey?.suspend() } else { services.hotkey?.resume() }
    }

    private func commit(_ chord: HotkeyChord) {
        guard chord != services.store.settings.hotkey else { return }  // same chord: `resume` puts it back
        pendingChord = chord
        services.store.update { $0.hotkey = chord }
    }

    func setTheme(_ name: String) {
        guard name != services.store.settings.themeName else { return }
        services.store.update { $0.themeName = name }
        refresh()
    }

    func setRows(_ n: Int) {
        let clamped = min(max(n, MonocleCore.Settings.visibleRowRange.lowerBound), MonocleCore.Settings.visibleRowRange.upperBound)
        if clamped != services.store.settings.visibleRowCount {
            services.store.update { $0.visibleRowCount = clamped }
        }
        refresh()
    }

    func setMaterial(_ choice: PanelMaterialChoice) {
        guard choice != ExtraSettings.panelMaterial(in: services.store.settings) else { return }
        services.store.update { ExtraSettings.setPanelMaterial(choice, in: &$0) }
        refresh()
    }

    func setShowRowShortcuts(_ on: Bool) {
        guard on != ExtraSettings.showRowShortcuts(in: services.store.settings) else { return }
        services.store.update { ExtraSettings.setShowRowShortcuts(on, in: &$0) }
        refresh()
    }

    /// Only the setting: the permission is asked for by the app, at the moment it is needed (SPEC 14, 20).
    func setInstantSendText(_ on: Bool) {
        guard on != ExtraSettings.instantSendText(in: services.store.settings) else { return }
        services.store.update { ExtraSettings.setInstantSendText(on, in: &$0) }
        refresh()
    }

    // MARK: The empty field (SPEC 24)

    static let keepInputTitle = "Keep what you typed"
    static let keepInputDetail = "Opening Monocle again soon shows it selected: Return repeats it, typing replaces it."
    static let recentItemsTitle = "Show recent items when nothing is typed"
    static let recentItemsDetail = "Your last few picks, to arrow down to."

    /// The pop-up's wording for each choice.
    static func title(of choice: KeepInputSetting) -> String {
        switch choice {
        case .never: return "Never"
        case .thirtySeconds: return "For 30 seconds"
        case .twoMinutes: return "For 2 minutes"
        case .always: return "Always"
        }
    }

    func setKeepInput(_ choice: KeepInputSetting) {
        guard choice != services.store.settings.keepInput else { return }
        services.store.update { $0.keepInput = choice }
        refresh()
    }

    func setShowRecentItems(_ on: Bool) {
        guard on != services.store.settings.showRecentItems else { return }
        services.store.update { $0.showRecentItems = on }
        refresh()
    }

    func setOpensAtLogin(_ on: Bool) {
        var problem: String?
        do {
            try services.launchAtLogin.setEnabled(on)
        } catch {
            problem = (error as? LaunchAtLoginError)?.description ?? error.localizedDescription
        }
        refreshLogin(error: problem)
    }

    func refreshLogin(error: String?) {
        var note = ""
        switch services.launchAtLogin.state {
        case .enabled:
            opensAtLogin = true
            canChangeLogin = true
        case .disabled:
            opensAtLogin = false
            canChangeLogin = true
        case .requiresApproval:
            opensAtLogin = true
            canChangeLogin = true
            note = SystemLaunchAtLogin.approvalMessage
        case .unavailable(let why):
            opensAtLogin = false
            canChangeLogin = false
            note = why
        }
        if let error { note = error }
        loginNote = note
        loginNoteIsProblem = error != nil
    }
}

struct GeneralPaneView: View {
    @Bindable var model: GeneralPaneModel
    var width: CGFloat = PaneMetrics.formWidth

    var body: some View {
        Form {
            Section {
                ShortcutRow(model: model)
                Toggle("Open at login", isOn: Binding(get: { model.opensAtLogin }, set: { model.setOpensAtLogin($0) }))
                    .settingsSwitch()
                    .disabled(!model.canChangeLogin)
            } footer: {
                if !model.loginNote.isEmpty { NoteText(text: model.loginNote, isProblem: model.loginNoteIsProblem) }
            }

            Section("Appearance") {
                if model.hasThumbnails {
                    ThemeGrid(names: model.themeNames, selected: model.themeName, thumbnail: { model.thumbnail($0) },
                              select: { model.setTheme($0) })
                        .frame(maxWidth: .infinity, alignment: .center)
                } else {
                    Picker("Theme", selection: Binding(get: { model.themeName }, set: { model.setTheme($0) })) {
                        ForEach(model.themeNames, id: \.self) { Text($0).tag($0) }
                    }
                    .disabled(model.themeNames.count < 2)
                }
                Picker(selection: Binding(get: { model.material }, set: { model.setMaterial($0) })) {
                    ForEach(PanelMaterialChoice.allCases, id: \.self) { Text($0.title).tag($0) }
                } label: {
                    RowLabel(title: "Panel material", detail: GeneralPaneModel.materialDetail)
                }
                .disabled(!model.materialApplies)
                LabeledContent("Visible rows") {
                    HStack(spacing: 4) {
                        Text("\(model.visibleRows)")
                            .monospacedDigit()
                        Stepper("Visible rows", value: Binding(get: { model.visibleRows }, set: { model.setRows($0) }),
                                in: MonocleCore.Settings.visibleRowRange)
                            .labelsHidden()
                    }
                }
                Toggle(isOn: Binding(get: { model.showRowShortcuts }, set: { model.setShowRowShortcuts($0) })) {
                    RowLabel(title: "Show ⌘-number hints", detail: GeneralPaneModel.rowShortcutsDetail)
                }
                .settingsSwitch()
            }

            Section("Search field") {
                Picker(selection: Binding(get: { model.keepInput }, set: { model.setKeepInput($0) })) {
                    ForEach(KeepInputSetting.allCases, id: \.self) { Text(GeneralPaneModel.title(of: $0)).tag($0) }
                } label: {
                    RowLabel(title: GeneralPaneModel.keepInputTitle, detail: GeneralPaneModel.keepInputDetail)
                }
                Toggle(isOn: Binding(get: { model.showRecentItems }, set: { model.setShowRecentItems($0) })) {
                    RowLabel(title: GeneralPaneModel.recentItemsTitle, detail: GeneralPaneModel.recentItemsDetail)
                }
                .settingsSwitch()
            }

            Section {
                InstantSendIntroRow(shortcut: model.shortcut)
                Toggle(GeneralPaneModel.instantSendTitle,
                       isOn: Binding(get: { model.instantSendText }, set: { model.setInstantSendText($0) }))
                    .settingsSwitch()
            } header: {
                Text("Instant Send")
            } footer: {
                NoteText(text: GeneralPaneModel.instantSendFootnote)
            }

        }
        .paneForm(width: width)
    }
}

/// The shortcut row, with the line about it under its label; the General tab and the first-run window share it.
struct ShortcutRow: View {
    var model: GeneralPaneModel
    var body: some View {
        HStack {
            RowLabel(title: "Keyboard shortcut", detail: model.hotkeyNote, isProblem: model.hotkeyNoteIsProblem)
            Spacer(minLength: 12)
            RecorderField(control: model.recorder)
                .frame(width: HotkeyRecorderControl.size.width, height: HotkeyRecorderControl.size.height)
        }
    }
}

/// What holding the shortcut does (SPEC 20), as an introductory row with its own tile.
struct InstantSendIntroRow: View {
    var shortcut: String
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            SymbolTile(symbol: "hand.point.up.left", color: .orange, side: 26)
            RowLabel(title: "Hold the shortcut to send what’s selected", detail: GeneralPaneModel.instantSendIntro(shortcut: shortcut))
        }
        .padding(.vertical, 2)
    }
}

/// The General tab.
@MainActor
final class GeneralPaneViewController: PaneHostingController<GeneralPaneView> {
    typealias Services = GeneralPaneModel.Services
    let model: GeneralPaneModel

    init(services: Services) {
        let model = GeneralPaneModel(services: services)
        self.model = model
        super.init(rootView: GeneralPaneView(model: model), title: "General")
        onAppear = { [weak model] in model?.activate() }
        onDisappear = { [weak model] in model?.deactivate() }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }

    var recorder: HotkeyRecorderControl { model.recorder }
    func activate() { model.activate() }
    func deactivate() { model.deactivate() }
}
