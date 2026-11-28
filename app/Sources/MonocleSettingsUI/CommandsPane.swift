import AppKit
import Observation
import SwiftUI
import MonocleCore
import MonocleUI

/// What the modules contributed to the settings window, as one list.
@MainActor
enum CommandsModel {
    /// The list's order: the answers typed most, then the searches, then what acts on the
    /// Mac, then how the launcher learns. A page not listed here (a module added later) goes
    /// after these, by title.
    static let order = ["Calc", "Currency", "WebSearch", "Clipboard", "Emoji", "AI", "RunningApps",
                        "SystemCommands", "SettingsPanes", "Actions", "Learning"]

    /// The modules' own pages that have something on them, in `order`. Empty when nothing is
    /// registered: the tab is then left out altogether. The status menu's switches are not
    /// repeated on a page of their own: each is on its module's page already (Clipboard History).
    static func panes(settingsPanes: [SettingsPane], menuCommands: [MenuCommand] = []) -> [SettingsPane] {
        // A page with nothing on it is left out (a module whose settings do not apply yet).
        let shown = settingsPanes.filter { !$0.fields().isEmpty }
        func rank(_ pane: SettingsPane) -> Int { order.firstIndex(of: pane.id) ?? order.count }
        return shown.enumerated().sorted { a, b in
            let (ra, rb) = (rank(a.element), rank(b.element))
            if ra != rb { return ra < rb }
            if ra == order.count, a.element.title != b.element.title {
                return a.element.title.localizedStandardCompare(b.element.title) == .orderedAscending
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Each feature's tile (DESIGN 6.3): a white symbol on a rounded square in a system colour.
    /// A page this table does not know keeps its own symbol on gray.
    static let tiles: [String: (symbol: String, color: Color)] = [
        "Calc": ("equal", .orange),
        "Currency": ("dollarsign", .green),
        "WebSearch": ("magnifyingglass", .indigo),
        "Clipboard": ("list.clipboard", .teal),
        "Emoji": ("face.smiling", .yellow),
        "AI": ("bubble.left.and.text.bubble.right", .orange),
        "RunningApps": ("square.stack.3d.up", .blue),
        "SystemCommands": ("power", .red),
        "SettingsPanes": ("gearshape", .gray),
        "Actions": ("terminal", .gray),
        "Learning": ("sparkles", .purple),
    ]

    static func tile(for pane: SettingsPane) -> (symbol: String, color: Color) {
        tiles[pane.id] ?? (pane.symbol, .gray)
    }
}

/// The Features tab's state: which feature is selected, and its fields.
@MainActor
@Observable
final class FeaturesPaneModel {
    @ObservationIgnored let panes: [SettingsPane]
    @ObservationIgnored let services: ModuleFieldServices
    @ObservationIgnored var window: () -> NSWindow? = { nil }
    private(set) var selectedPaneID: String?
    private(set) var fields: ModuleFieldsModel?

    init(panes: [SettingsPane], services: ModuleFieldServices) {
        self.panes = panes
        self.services = services
        if let first = panes.first { select(first.id) }
    }

    var selectedPane: SettingsPane? { panes.first { $0.id == selectedPaneID } }

    /// Clicking the empty part of the list selects nothing; the page that was showing stays.
    func select(_ id: String?) {
        guard let pane = panes.first(where: { $0.id == id }), pane.id != selectedPaneID else { return }
        fields?.commitAllDrafts()
        selectedPaneID = pane.id
        let model = ModuleFieldsModel(services: services, fields: pane.fields)
        model.window = window
        fields = model
    }

    /// Up and down arrows in the list.
    func moveSelection(by step: Int) { select(movedSelection(selectedPaneID, by: step, in: panes.map(\.id))) }
}

struct FeaturesPaneView: View {
    @Bindable var model: FeaturesPaneModel

    var body: some View {
        HStack(spacing: 0) {
            FeatureList(model: model)
                .frame(width: PaneMetrics.featureListWidth)
            Divider()
            if let fields = model.fields, let pane = model.selectedPane {
                let tile = CommandsModel.tile(for: pane)
                Form {
                    ModuleFieldsSections(model: fields, title: pane.title, symbol: tile.symbol, tint: tile.color)
                }
                .formStyle(.grouped)
                .id(pane.id)
            } else {
                Spacer()
            }
        }
        .frame(width: PaneMetrics.featuresSize.width, height: PaneMetrics.featuresSize.height)
    }
}

/// The features as a sidebar (the list-and-detail of System Settings and Mail's Accounts): tile
/// and name per row, the full height of the pane, no box round it, a divider beside it. Drawn
/// with plain views rather than `List(.sidebar)`, whose rows an off-screen render leaves blank;
/// it looks and behaves the same (rounded selection in the selection colour, arrows move it).
struct FeatureList: View {
    var model: FeaturesPaneModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(model.panes, id: \.id) { pane in
                let tile = CommandsModel.tile(for: pane)
                let selected = model.selectedPaneID == pane.id
                HStack(spacing: 6) {
                    SymbolTile(symbol: tile.symbol, color: tile.color)
                    Text(pane.title).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .frame(height: 28)
                .foregroundStyle(selected ? AnyShapeStyle(Color.white) : AnyShapeStyle(.primary))
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color(nsColor: .selectedContentBackgroundColor))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { model.select(pane.id) }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 12)
        .frame(maxHeight: .infinity)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { model.moveSelection(by: -1); return .handled }
        .onKeyPress(.downArrow) { model.moveSelection(by: 1); return .handled }
    }
}

/// The Features tab: every feature module's page, a list of them on the left and the selected
/// one's grouped form on the right. One tab for all of them: a toolbar tab each would not fit.
@MainActor
final class CommandsPaneViewController: PaneHostingController<FeaturesPaneView> {
    /// The tab's name. Its pages are Calculator, Currency, Emoji, the assistants and so on: the
    /// launcher's features, of which commands are only some.
    static let tabTitle = "Features"
    static let tabSymbol = "square.grid.2x2"
    static var height: CGFloat { PaneMetrics.featuresSize.height }

    /// The list, for selecting a page by id (tests and the presenter).
    @MainActor
    struct Sidebar {
        let model: FeaturesPaneModel
        func select(_ id: String?) { model.select(id) }
        var selectedID: String? { model.selectedPaneID }
    }

    let model: FeaturesPaneModel
    var panes: [SettingsPane] { model.panes }

    init(panes: [SettingsPane], services: ModuleFieldServices = .inert) {
        let model = FeaturesPaneModel(panes: panes, services: services)
        self.model = model
        super.init(rootView: FeaturesPaneView(model: model), title: CommandsPaneViewController.tabTitle, sizing: [])
        preferredContentSize = PaneMetrics.featuresSize
        model.window = { [weak self] in self?.view.window }
        // Values may have changed elsewhere (the status menu, a hand edit) since the tab was last shown.
        onAppear = { [weak model] in model?.fields?.sync() }
        onDisappear = { [weak model] in model?.fields?.commitAllDrafts() }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }

    var sidebar: Sidebar { Sidebar(model: model) }
    var selectedPaneID: String? { model.selectedPaneID }
    /// The selected page's fields.
    var fieldsView: ModuleFieldsModel? { model.fields }

    func show(paneID: String?) { model.select(paneID) }

    /// A module said its page changed by itself (`ModuleRegistrar.settingsPaneDidChange`): if
    /// that page is the one showing, its fields are read again; the controls stay where they are.
    func paneDidChange(_ id: String) {
        guard id == model.selectedPaneID else { return }
        model.fields?.sync()
    }
}

// MARK: About

struct AboutView: View {
    var icon: NSImage?
    var version: String
    var tagline: String

    var body: some View {
        VStack(spacing: 0) {
            AppIconImage(icon: icon, side: 96)
                .padding(.bottom, 12)
            Text("Monocle")
                .font(.system(size: 22, weight: .semibold))
            Text(AboutPaneViewController.versionText(version))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .padding(.top, 2)
            Text(tagline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            Text(AboutPaneViewController.copyright)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .padding(.top, 10)
        }
        .padding(.horizontal, 40)
        .padding(.top, 28)
        .padding(.bottom, 32)
        .frame(width: PaneMetrics.aboutWidth)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The About window's content (the status menu's About Monocle): the icon, the version, what
/// this is, and the copyright line, as the standard About panel lays them out.
@MainActor
final class AboutPaneViewController: PaneHostingController<AboutView> {
    /// What this build does; files are named when a module provides file search.
    static let tagline = "A fast keyboard launcher for apps, commands and answers."
    static let taglineWithFiles = "A fast keyboard launcher for apps, files and commands."
    /// Monocle's NSHumanReadableCopyright (scripts/make_app.sh writes it), or the same words
    /// outside the app (a test runner's bundle has a copyright of its own).
    static var copyright: String {
        let main = Bundle.main
        if main.bundleIdentifier == "app.monocle.personal",
           let line = main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String { return line }
        return "Copyright \u{00A9} 2026. All rights reserved."
    }
    static let windowTitle = "About Monocle"

    static func versionText(_ version: String) -> String { "Version \(version)" }

    let version: String
    let icon: NSImage?
    let tagline: String

    init(version: String, icon: NSImage?, findsFiles: Bool = false) {
        self.version = version
        self.icon = icon
        tagline = findsFiles ? AboutPaneViewController.taglineWithFiles : AboutPaneViewController.tagline
        super.init(rootView: AboutView(icon: icon, version: version, tagline: tagline), title: "About")
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError("not used") }
}
