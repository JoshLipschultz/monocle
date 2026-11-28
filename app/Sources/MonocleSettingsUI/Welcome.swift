import AppKit
import Observation
import SwiftUI
import MonocleCore
import MonocleUI

/// The folders step of the first launch: turn file search on and choose where it looks.
///
/// Nothing is written until `apply()` (Done, on the last step). File search is off until then
/// (it is off in a fresh installation), so Done is the moment the index first reads the folders
/// and macOS asks about each of them: the moment the user has just read that it will. Closing
/// the window without Done leaves file search off.
@MainActor
@Observable
final class FileSearchStepModel {
    struct Services {
        var store: SettingsStore
        /// The index whose switch Done sets. Looked up when Done is clicked.
        var index: () -> (any IndexStatusSource)?
        var home: String
    }

    static let intro = "Files and folders in the places you choose appear as you type their names."
    static let permissionNote = "When you finish, macOS asks once for each folder whether Monocle may read it."
    static let offNote = "File search stays off and macOS asks for nothing. You can turn it on later in Settings."
    static let noFoldersNote = "No folder is chosen, so file search stays off. You can turn it on later in Settings."

    @ObservationIgnored let services: Services
    let folders = IndexPaneModel.standardFolders
    private(set) var isEnabled = true
    private(set) var ticks: [Bool]

    init(services: Services) {
        self.services = services
        ticks = IndexPaneModel.initialTicks(folders: services.store.settings.indexedFolders, home: services.home)
    }

    func setEnabled(_ on: Bool) { isEnabled = on }

    func setTick(_ index: Int, _ on: Bool) {
        guard ticks.indices.contains(index) else { return }
        ticks[index] = on
    }

    /// The folders Done would write (the list as it is when file search is left off).
    var chosenFolders: [String] {
        IndexPaneModel.chosenFolders(enabled: isEnabled, ticks: ticks, existing: services.store.settings.indexedFolders,
                                     home: services.home)
    }

    /// Done switches file search on: the switch is on and there is a folder to look in.
    var turnsFileSearchOn: Bool { isEnabled && !chosenFolders.isEmpty }

    /// The line under the folders.
    var note: String {
        !isEnabled ? FileSearchStepModel.offNote : chosenFolders.isEmpty ? FileSearchStepModel.noFoldersNote : FileSearchStepModel.permissionNote
    }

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

/// The first launch (SPEC 17, DESIGN 6.5): a window of its own with three short steps, the
/// shortcut, the folders file search reads (when a module provides file search) and the theme.
@MainActor
@Observable
final class WelcomeModel {
    enum Step: Equatable { case shortcut, folders, theme }

    static let windowTitle = "Welcome to Monocle"

    @ObservationIgnored let general: GeneralPaneModel
    @ObservationIgnored let files: FileSearchStepModel?
    /// The app's icon for the header; nil draws the menu-bar glyph.
    @ObservationIgnored let icon: NSImage?
    let steps: [Step]
    private(set) var stepIndex = 0
    /// Done was clicked and the choices are written: the window closes.
    @ObservationIgnored var onFinish: () -> Void = {}

    init(general: GeneralPaneModel, files: FileSearchStepModel?, icon: NSImage? = nil) {
        self.general = general
        self.files = files
        self.icon = icon
        steps = files == nil ? [.shortcut, .theme] : [.shortcut, .folders, .theme]
        general.activate()
    }

    var step: Step { steps[stepIndex] }
    var isLast: Bool { stepIndex == steps.count - 1 }
    var canGoBack: Bool { stepIndex > 0 }
    var nextTitle: String { isLast ? "Done" : "Continue" }

    /// Each step's own title: the same title three times read as if nothing had moved on.
    var title: String {
        switch step {
        case .shortcut: return WelcomeModel.windowTitle
        case .folders: return "Choose Where to Look"
        case .theme: return "Choose a Look"
        }
    }

    /// The line under the title, about the step that shows.
    var subtitle: String {
        switch step {
        case .shortcut: return "Choose the keys that open Monocle from any app."
        case .folders: return "Choose where Monocle looks for files."
        case .theme: return "Choose how the launcher looks."
        }
    }

    func show(step index: Int) {
        guard steps.indices.contains(index), index != stepIndex else { return }
        // Leaving the shortcut step stops the recorder and gives the hotkey back.
        if step == .shortcut { general.recorder.cancelRecording() }
        stepIndex = index
    }

    func back() { show(step: stepIndex - 1) }

    /// Continue, or Done on the last step: the folders are written and the window is finished with.
    func next() {
        if isLast {
            general.recorder.cancelRecording()
            files?.apply()
            onFinish()
        } else {
            show(step: stepIndex + 1)
        }
    }

    /// The window is closing or its content is being replaced.
    func deactivate() { general.deactivate() }
}

struct WelcomeView: View {
    @Bindable var model: WelcomeModel
    static let size = CGSize(width: PaneMetrics.welcomeWidth, height: 620)

    var body: some View {
        VStack(spacing: 0) {
            // The step's content sits in the middle of the room above the buttons: the steps differ
            // in height and the window does not (it would jump under the pointer between steps).
            VStack(spacing: 0) {
                VStack(spacing: 6) {
                    AppIconImage(icon: model.icon, side: 64)
                        .padding(.bottom, 6)
                    Text(model.title)
                        .font(.system(size: 22, weight: .bold))
                    Text(model.subtitle)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 32)
                .padding(.bottom, 4)

                Form {
                    switch model.step {
                    case .shortcut:
                        Section {
                            ShortcutRow(model: model.general)
                        }
                        Section {
                            InstantSendIntroRow(shortcut: model.general.shortcut)
                        } footer: {
                            NoteText(text: "Reading selected text in other apps is off until you turn it on in Settings.")
                        }
                    case .folders:
                        if let files = model.files { FoldersStepSections(model: files) }
                    case .theme:
                        Section {
                            ThemeGrid(names: model.general.themeNames, selected: model.general.themeName,
                                      thumbnail: { model.general.thumbnail($0) }, select: { model.general.setTheme($0) },
                                      columns: 4, tileSize: CGSize(width: 96, height: 62))
                                .frame(maxWidth: .infinity, alignment: .center)
                        } footer: {
                            NoteText(text: "You can change the theme, and everything else, later in Settings.")
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: .infinity, alignment: .center)

            Divider()
            HStack(spacing: 8) {
                PageDots(count: model.steps.count, current: model.stepIndex)
                Spacer()
                if model.canGoBack {
                    Button("Back") { model.back() }
                        .frame(minWidth: 72)
                }
                Button(model.nextTitle) { model.next() }
                    .keyboardShortcut(.defaultAction)
                    .frame(minWidth: 72)
            }
            .padding(20)
        }
        .frame(width: WelcomeView.size.width, height: WelcomeView.size.height)
    }
}

/// The folders step's two sections: the switch, then the folders to tick.
struct FoldersStepSections: View {
    var model: FileSearchStepModel

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { model.isEnabled }, set: { model.setEnabled($0) })) {
                RowLabel(title: IndexPaneModel.enableTitle, detail: FileSearchStepModel.intro)
            }
            .settingsSwitch()
        }
        Section {
            // Checkboxes: several things picked from a list (DESIGN 6.4).
            ForEach(Array(model.folders.enumerated()), id: \.offset) { i, folder in
                Toggle(isOn: Binding(get: { model.ticks[i] }, set: { model.setTick(i, $0) })) {
                    Label {
                        Text(folder.title)
                    } icon: {
                        Image(nsImage: NSImage(named: NSImage.folderName) ?? NSImage()).resizable().frame(width: 16, height: 16)
                    }
                }
                .toggleStyle(.checkbox)
            }
        } header: {
            Text("Look in")
        } footer: {
            NoteText(text: model.note)
        }
        .disabled(!model.isEnabled)
    }
}

/// "1 of 3" as dots (DESIGN 6.5).
struct PageDots: View {
    var count: Int
    var current: Int
    var body: some View {
        HStack(spacing: 7) {
            ForEach(0..<count, id: \.self) { i in
                Circle()
                    .fill(i == current ? AnyShapeStyle(Color.primary.opacity(0.75)) : AnyShapeStyle(Color.primary.opacity(0.2)))
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current + 1) of \(count)")
    }
}

/// The first-run window's content.
@MainActor
final class WelcomeViewController: PaneHostingController<WelcomeView> {
    let model: WelcomeModel

    init(general: GeneralPaneModel, files: FileSearchStepModel?, icon: NSImage? = nil) {
        let model = WelcomeModel(general: general, files: files, icon: icon)
        self.model = model
        super.init(rootView: WelcomeView(model: model), title: WelcomeModel.windowTitle, sizing: [])
        preferredContentSize = WelcomeView.size
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }

    func deactivate() { model.deactivate() }
}
