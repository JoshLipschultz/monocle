import AppKit
import MonocleCore
import MonocleUI

/// The General tab: the shortcut, theme, visible rows, launch at login. Every control
/// writes through the `SettingsStore` at once; the app observes the store and
/// re-registers the hotkey, switches theme and resizes the list by itself.
@MainActor
final class GeneralPaneViewController: NSViewController {
    struct Services {
        var store: SettingsStore
        var hotkey: (any HotkeyStatusSource)?
        var themes: (any ThemeCatalog)?
        var launchAtLogin: any LaunchAtLoginService
        var keyName: (Int) -> String
        /// The first launch: the line under the recorder says which shortcut opens the launcher.
        var showsWelcome = false
        /// A picture of the launcher in the named theme, or nil when only names are known.
        var themePreview: (String) -> CGImage?
    }

    static let hotkeyHelp = "Click the shortcut, then press the keys you want. Escape keeps the current one."

    /// The first thing a new user needs to know, shown once (see `Services.showsWelcome`).
    static func welcomeLine(shortcut: String) -> String {
        "Press \(shortcut) anywhere to open Monocle. To change it, click the shortcut, then press the keys you want."
    }
    static let previewSize = NSSize(width: 300, height: 100)

    private let services: Services
    private var observation: SettingsStore.Observation?
    private var form = Form()

    let recorder: HotkeyRecorderControl
    let hotkeyNote = Form.note(GeneralPaneViewController.hotkeyHelp, width: PaneMetrics.controlColumn)
    let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let previewView = NSImageView()
    let rowsField = NSTextField(string: "")
    let rowsStepper = NSStepper()
    let loginCheckbox = NSButton(checkboxWithTitle: "Launch Monocle at login", target: nil, action: nil)
    let loginNote = Form.note("", width: PaneMetrics.controlColumn)
    /// The chord last written by the recorder, until the app has accepted or reverted it.
    private var pendingChord: HotkeyChord?
    private var loginNoteRow: NSGridRow?

    init(services: Services) {
        self.services = services
        recorder = HotkeyRecorderControl(chord: services.store.settings.hotkey, keyName: services.keyName)
        super.init(nibName: nil, bundle: nil)
        title = "General"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var hasPreview: Bool { services.themePreview(services.store.settings.themeName) != nil
        || (services.themes?.themeNames ?? []).contains { services.themePreview($0) != nil } }

    override func loadView() {
        let showsPreview = hasPreview
        let root = makePaneRoot(height: 300)

        // Hotkey
        form.row("Shortcut", recorder)
        form.noteRow(hotkeyNote)
        showHotkeyMessage(nil, isProblem: false)
        recorder.onRecordingChange = { [weak self] recording in self?.recordingChanged(recording) }
        recorder.onCommit = { [weak self] chord in self?.commit(chord) }
        recorder.onMessage = { [weak self] message in self?.showHotkeyMessage(message, isProblem: message != nil) }
        form.separator()

        // Theme
        themePopup.translatesAutoresizingMaskIntoConstraints = false
        themePopup.widthAnchor.constraint(equalToConstant: 200).isActive = true
        form.onAction(themePopup) { [weak self] _ in self?.themePicked() }
        form.row("Theme", themePopup)
        if showsPreview {
            previewView.imageScaling = .scaleProportionallyUpOrDown
            previewView.imageAlignment = .alignTopLeft
            previewView.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                previewView.widthAnchor.constraint(equalToConstant: GeneralPaneViewController.previewSize.width),
                previewView.heightAnchor.constraint(equalToConstant: GeneralPaneViewController.previewSize.height),
            ])
            form.row("", previewView, top: true)
        }

        // Visible rows
        rowsField.alignment = .right
        rowsField.translatesAutoresizingMaskIntoConstraints = false
        rowsField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = NSNumber(value: Settings.visibleRowRange.lowerBound)
        formatter.maximum = NSNumber(value: Settings.visibleRowRange.upperBound)
        formatter.allowsFloats = false
        rowsField.formatter = formatter
        rowsStepper.minValue = Double(Settings.visibleRowRange.lowerBound)
        rowsStepper.maxValue = Double(Settings.visibleRowRange.upperBound)
        rowsStepper.increment = 1
        rowsStepper.valueWraps = false
        form.onAction(rowsField) { [weak self] c in self?.setRows(c.integerValue) }
        form.onAction(rowsStepper) { [weak self] c in self?.setRows(c.integerValue) }
        form.row("Visible rows", hstack([rowsField, rowsStepper], spacing: 4))
        form.note("The list scrolls when there are more results than rows.")
        form.separator()

        // Launch at login
        form.onAction(loginCheckbox) { [weak self] _ in self?.loginToggled() }
        form.row("Startup", loginCheckbox)
        loginNoteRow = form.noteRow(loginNote)

        form.install(in: root)
        view = root
        refresh()
        refreshLogin(error: nil)
    }

    /// The tab is as tall as its form; a message that appears or wraps makes the window grow with it.
    private func updateHeight() {
        guard isViewLoaded else { return }
        let size = NSSize(width: PaneMetrics.width, height: form.fittingHeight())
        if size != preferredContentSize {
            preferredContentSize = size
            onSizeChange?()
        }
    }

    /// Told when the tab's height changed, for a container that is not a tab view (the first launch).
    var onSizeChange: (() -> Void)?

    /// The label column, for layout tests.
    var formLabels: [NSTextField] { form.labels }

    override func viewWillAppear() {
        super.viewWillAppear()
        activate()
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        deactivate()
    }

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

    // MARK: Showing the settings

    func refresh() {
        let settings = services.store.settings
        if !recorder.isRecording { recorder.setChord(settings.hotkey) }

        let names = services.themes?.themeNames ?? []
        var shown = names
        // A theme named in settings.json that is not installed is still listed, so the pop-up says what is saved.
        if !names.contains(where: { $0.caseInsensitiveCompare(settings.themeName) == .orderedSame }) { shown.append(settings.themeName) }
        if themePopup.itemTitles != shown {
            themePopup.removeAllItems()
            themePopup.addItems(withTitles: shown)
        }
        if let match = shown.first(where: { $0.caseInsensitiveCompare(settings.themeName) == .orderedSame }) {
            themePopup.selectItem(withTitle: match)
        }
        themePopup.isEnabled = shown.count > 1
        if let image = services.themePreview(settings.themeName) {
            previewView.image = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        } else {
            previewView.image = nil
        }

        rowsField.integerValue = settings.visibleRowCount
        rowsStepper.integerValue = settings.visibleRowCount
    }

    private func settingsChanged(from old: Settings, to new: Settings) {
        // The app goes back to the previous chord when the new one cannot be registered, and
        // writes that back to the settings: that is the only way a pending chord changes again.
        if let pending = pendingChord, old.hotkey == pending, new.hotkey != pending {
            pendingChord = nil
            let name = HotkeyRecorderModel.display(pending, keyName: services.keyName)
            let kept = HotkeyRecorderModel.display(new.hotkey, keyName: services.keyName)
            showHotkeyMessage("\(name) is not available; another app or the system may be using it. Still using \(kept).",
                              isProblem: true)
        }
        refresh()
    }

    /// What the line under the recorder says when there is nothing to report.
    var restingHotkeyNote: String {
        guard services.showsWelcome else { return GeneralPaneViewController.hotkeyHelp }
        let shortcut = HotkeyRecorderModel.display(services.store.settings.hotkey, keyName: services.keyName)
        return GeneralPaneViewController.welcomeLine(shortcut: shortcut)
    }

    func showHotkeyMessage(_ message: String?, isProblem: Bool) {
        hotkeyNote.stringValue = message ?? restingHotkeyNote
        hotkeyNote.textColor = isProblem ? .systemRed : .secondaryLabelColor
        updateHeight()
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

    private func themePicked() {
        guard let name = themePopup.titleOfSelectedItem, name != services.store.settings.themeName else { return }
        services.store.update { $0.themeName = name }
    }

    private func setRows(_ n: Int) {
        let clamped = min(max(n, Settings.visibleRowRange.lowerBound), Settings.visibleRowRange.upperBound)
        if clamped != services.store.settings.visibleRowCount {
            services.store.update { $0.visibleRowCount = clamped }
        }
        refresh()
    }

    private func loginToggled() {
        var problem: String?
        do {
            try services.launchAtLogin.setEnabled(loginCheckbox.state == .on)
        } catch {
            problem = (error as? LaunchAtLoginError)?.description ?? error.localizedDescription
        }
        refreshLogin(error: problem)
    }

    func refreshLogin(error: String?) {
        var note = ""
        switch services.launchAtLogin.state {
        case .enabled:
            loginCheckbox.state = .on
            loginCheckbox.isEnabled = true
        case .disabled:
            loginCheckbox.state = .off
            loginCheckbox.isEnabled = true
        case .requiresApproval:
            loginCheckbox.state = .on
            loginCheckbox.isEnabled = true
            note = SystemLaunchAtLogin.approvalMessage
        case .unavailable(let why):
            loginCheckbox.state = .off
            loginCheckbox.isEnabled = false
            note = why
        }
        if let error { note = error }
        loginNote.stringValue = note
        loginNote.textColor = error == nil ? .secondaryLabelColor : .systemRed
        loginNoteRow?.isHidden = note.isEmpty
        updateHeight()
    }
}
