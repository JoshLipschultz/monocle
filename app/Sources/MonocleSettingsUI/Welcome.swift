import AppKit
import MonocleCore

/// The second step of the first launch: turn file search on and choose where it looks.
///
/// Nothing is written until `apply()` (the Done button). File search is off until then (it is
/// off in a fresh installation), so Done is the moment the index first reads the folders and
/// macOS asks about each of them: the moment the user has just read that it will. Closing the
/// window without Done leaves file search off.
@MainActor
final class FileSearchStepViewController: NSViewController {
    struct Services {
        var store: SettingsStore
        /// The index whose switch Done sets. Looked up when Done is clicked.
        var index: () -> (any IndexStatusSource)?
        var home: String
    }

    static let intro = "Files and folders in the places you choose appear in Monocle as you type their names."
    static let permissionNote = "When you click Done, macOS asks whether Monocle may access these folders, once for each folder. If you choose Don’t Allow, you can allow it later in System Settings > Privacy & Security > Files & Folders."
    static let offNote = "File search stays off and macOS will not ask for anything. You can turn it on later in Settings > File Search."
    static let noFoldersNote = "No folder is ticked, so file search stays off. You can turn it on later in Settings > File Search."
    static let laterNote = "Other folders, and what is left out, are in Settings > File Search."

    private let services: Services
    private let form = Form()

    let enableCheckbox = NSButton(checkboxWithTitle: IndexPaneModel.enableTitle, target: nil, action: nil)
    private(set) var folderCheckboxes: [NSButton] = []
    let noteLabel = Form.note("", width: PaneMetrics.controlColumn)
    let laterLabel = Form.note(FileSearchStepViewController.laterNote, width: PaneMetrics.controlColumn)
    private var laterRow: NSGridRow?

    init(services: Services) {
        self.services = services
        super.init(nibName: nil, bundle: nil)
        title = "File Search"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var formLabels: [NSTextField] { form.labels }

    var isEnabled: Bool { enableCheckbox.state == .on }
    var ticks: [Bool] { folderCheckboxes.map { $0.state == .on } }

    /// The folders Done would write (the list as it is when file search is left off).
    var chosenFolders: [String] {
        IndexPaneModel.chosenFolders(enabled: isEnabled, ticks: ticks,
                                     existing: services.store.settings.indexedFolders, home: services.home)
    }

    /// Done switches file search on: the box is ticked and there is a folder to look in.
    var turnsFileSearchOn: Bool { isEnabled && !chosenFolders.isEmpty }

    override func loadView() {
        let root = makePaneRoot(height: 320)

        enableCheckbox.state = .on
        form.onAction(enableCheckbox) { [weak self] _ in self?.refresh() }
        form.row("File search", enableCheckbox)
        form.note(FileSearchStepViewController.intro)

        let initial = IndexPaneModel.initialTicks(folders: services.store.settings.indexedFolders, home: services.home)
        for (folder, ticked) in zip(IndexPaneModel.standardFolders, initial) {
            let box = NSButton(checkboxWithTitle: folder.title, target: nil, action: nil)
            box.state = ticked ? .on : .off
            form.onAction(box) { [weak self] _ in self?.refresh() }
            folderCheckboxes.append(box)
        }
        let column = NSStackView(views: folderCheckboxes)
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        // The label sits on the first checkbox's line.
        let foldersRow = form.row("Look in", column, top: true, labelOffset: 0)
        foldersRow.topPadding = 4
        form.noteRow(noteLabel)
        form.grid.row(at: form.grid.numberOfRows - 2).bottomPadding = 2
        laterRow = form.noteRow(laterLabel)

        form.install(in: root)
        view = root
        refresh()
    }

    func refresh() {
        for box in folderCheckboxes { box.isEnabled = isEnabled }
        noteLabel.stringValue = !isEnabled ? FileSearchStepViewController.offNote
            : chosenFolders.isEmpty ? FileSearchStepViewController.noFoldersNote : FileSearchStepViewController.permissionNote
        // The off notes already say where to go later.
        laterRow?.isHidden = !turnsFileSearchOn
        let size = NSSize(width: PaneMetrics.width, height: form.fittingHeight())
        if size != preferredContentSize {
            preferredContentSize = size
            onSizeChange?()
        }
    }

    /// Told when the step's height changed (the note under the folders is one to three lines).
    var onSizeChange: (() -> Void)?

    /// Writes the choice: the folders first, then the switch, so the index is made once, over
    /// the folders the user ticked. Switching it on is when macOS asks. Left off, the folder
    /// list in the settings is not touched.
    func apply() {
        guard turnsFileSearchOn else {
            services.index()?.setEnabled(false)
            return
        }
        let folders = chosenFolders
        if folders != services.store.settings.indexedFolders { services.store.update { $0.indexedFolders = folders } }
        services.index()?.setEnabled(true)
    }
}

/// The first launch when there is file search to set up: the General tab (the shortcut), then
/// the file search step, with Continue, Back and Done underneath. Shown in the settings window
/// in place of the tabs; the tabs are back the next time the window opens.
@MainActor
final class WelcomeViewController: NSViewController {
    static let barHeight: CGFloat = 53
    static let windowTitle = "Welcome to Monocle"

    let general: GeneralPaneViewController
    let files: FileSearchStepViewController
    private(set) var stepIndex = 0
    /// Done was clicked and the folders are written: the window closes.
    var onFinish: () -> Void = {}
    /// `preferredContentSize` changed: the window is resized around its top-left corner.
    var onSizeChange: () -> Void = {}

    let stepLabel = NSTextField(labelWithString: "")
    let backButton = NSButton(title: "Back", target: nil, action: nil)
    let nextButton = NSButton(title: "Continue", target: nil, action: nil)
    private let separator = NSBox()
    private let bar = FlippedView()
    private var trampolines: [ActionTrampoline] = []

    init(general: GeneralPaneViewController, files: FileSearchStepViewController) {
        self.general = general
        self.files = files
        super.init(nibName: nil, bundle: nil)
        title = WelcomeViewController.windowTitle
        addChild(general)
        addChild(files)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var steps: [NSViewController] { [general, files] }
    var currentStep: NSViewController { steps[stepIndex] }

    override func loadView() {
        let root = makePaneRoot(height: 300)
        separator.boxType = .separator
        root.addSubview(separator)
        root.addSubview(bar)

        stepLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        stepLabel.textColor = .secondaryLabelColor
        bar.addSubview(stepLabel)
        for (button, handler) in [(backButton, { [weak self] in self?.back() } as () -> Void),
                                  (nextButton, { [weak self] in self?.next() })] {
            let t = ActionTrampoline { _ in handler() }
            trampolines.append(t)
            button.target = t
            button.action = #selector(ActionTrampoline.fire(_:))
            bar.addSubview(button)
        }
        nextButton.keyEquivalent = "\r"
        view = root
        general.onSizeChange = { [weak self] in self.map { $0.stepResized($0.general) } }
        files.onSizeChange = { [weak self] in self.map { $0.stepResized($0.files) } }
        show(step: 0)
    }

    /// A step grew or shrank (a message under the recorder, the note under the folders).
    private func stepResized(_ step: NSViewController) {
        if isViewLoaded, step === currentStep { arrange() }
    }

    func show(step index: Int) {
        guard steps.indices.contains(index) else { return }
        let old = currentStep
        if old.isViewLoaded, old.view.superview === view { old.view.removeFromSuperview() }
        // Leaving the shortcut step stops the recorder and gives the hotkey back.
        if old === general, index != 0 { general.deactivate() }
        stepIndex = index
        view.addSubview(currentStep.view, positioned: .below, relativeTo: separator)
        if currentStep === general { general.activate() }
        stepLabel.stringValue = "Step \(index + 1) of \(steps.count)"
        backButton.isHidden = index == 0
        nextButton.title = index == steps.count - 1 ? "Done" : "Continue"
        arrange()
    }

    /// The step at the top, the bar under it; the window follows `preferredContentSize`.
    private func arrange() {
        let width = PaneMetrics.width
        let stepSize = currentStep.preferredContentSize
        let stepHeight = stepSize.height > 0 ? stepSize.height : currentStep.view.frame.height
        currentStep.view.frame = NSRect(x: 0, y: 0, width: width, height: stepHeight)
        separator.frame = NSRect(x: 0, y: stepHeight, width: width, height: 1)
        bar.frame = NSRect(x: 0, y: stepHeight + 1, width: width, height: WelcomeViewController.barHeight - 1)

        let margin = PaneMetrics.margin
        var x = width - margin
        for button in [nextButton, backButton] where !button.isHidden {
            button.sizeToFit()
            let w = max(84, ceil(button.frame.width))
            let h = button.frame.height
            button.frame = NSRect(x: x - w, y: ((bar.frame.height - h) / 2).rounded(), width: w, height: h)
            x -= w + 8
        }
        stepLabel.sizeToFit()
        stepLabel.frame.origin = NSPoint(x: margin, y: ((bar.frame.height - stepLabel.frame.height) / 2).rounded())

        let size = NSSize(width: width, height: stepHeight + WelcomeViewController.barHeight)
        if size != preferredContentSize {
            preferredContentSize = size
            onSizeChange()
        }
    }

    func back() { show(step: stepIndex - 1) }

    /// Continue, or Done on the last step: the folders are written and the window is finished with.
    func next() {
        if stepIndex < steps.count - 1 {
            show(step: stepIndex + 1)
        } else {
            files.apply()
            onFinish()
        }
    }

    /// The window is closing or its content is being replaced.
    func deactivate() { general.deactivate() }
}
