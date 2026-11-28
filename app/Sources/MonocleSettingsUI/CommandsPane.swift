import AppKit
import MonocleCore
import MonocleUI

/// What the modules contributed to the settings window, as one list.
@MainActor
enum CommandsModel {
    /// The sidebar's order: the answers typed most, then the searches, then what acts on the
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
}

/// The tab for everything the feature modules registered: a list of them on
/// the left, the selected one's settings on the right. One tab for all of
/// them, because a toolbar tab each would not fit the toolbar.
@MainActor
final class CommandsPaneViewController: NSViewController {
    /// The tab's name. Its pages are Calculator, Currency, Emoji, the assistants and so on: the
    /// launcher's features, of which commands are only some.
    static let tabTitle = "Features"
    static let tabSymbol = "square.grid.2x2"
    static let sidebarWidth: CGFloat = 200
    static let height: CGFloat = 440

    let panes: [SettingsPane]
    /// The applications and the confirmation alert the pages may need. Inert unless the
    /// settings window passes the real ones.
    private let services: ModuleFieldServices
    let sidebar = SimpleListView(rowHeight: 28, isSidebar: true)
    private let scroll = NSScrollView()
    private let titleLabel = NSTextField(labelWithString: "")
    private(set) var fieldsView: ModuleFieldsView?
    private(set) var selectedPaneID: String?

    init(panes: [SettingsPane], services: ModuleFieldServices = .inert) {
        self.panes = panes
        self.services = services
        super.init(nibName: nil, bundle: nil)
        title = CommandsPaneViewController.tabTitle
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var detailWidth: CGFloat { PaneMetrics.width - CommandsPaneViewController.sidebarWidth - 1 }

    override func loadView() {
        let root = makePaneRoot(height: CommandsPaneViewController.height)
        preferredContentSize = root.frame.size
        let h = root.frame.height
        let sw = CommandsPaneViewController.sidebarWidth

        sidebar.frame = NSRect(x: 10, y: 12, width: sw - 20, height: h - 24)
        sidebar.setRows(panes.map { ListRow(id: $0.id, symbol: $0.symbol, title: $0.title) }, selecting: nil)
        sidebar.onSelectionChange = { [weak self] id in self?.show(paneID: id) }
        root.addSubview(sidebar)

        let divider = NSBox(frame: NSRect(x: sw, y: 0, width: 1, height: h))
        divider.boxType = .separator
        root.addSubview(divider)

        titleLabel.font = .boldSystemFont(ofSize: 15)
        titleLabel.frame = NSRect(x: sw + 1 + PaneMetrics.margin, y: 14, width: detailWidth - 2 * PaneMetrics.margin, height: 20)
        root.addSubview(titleLabel)

        scroll.frame = NSRect(x: sw + 1, y: 40, width: detailWidth, height: h - 40)
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        root.addSubview(scroll)

        view = root
        if let first = panes.first { sidebar.select(first.id) }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        // Values may have changed elsewhere (the status menu, a hand edit) since the tab was last shown.
        fieldsView?.sync()
    }

    /// A module said its page changed by itself (`ModuleRegistrar.settingsPaneDidChange`): if
    /// that page is the one showing, its fields are read again; the controls stay where they are.
    func paneDidChange(_ id: String) {
        guard id == selectedPaneID else { return }
        fieldsView?.sync()
    }

    func show(paneID: String?) {
        // Clicking the empty part of the list selects nothing; the page that was showing stays.
        guard let pane = panes.first(where: { $0.id == paneID }) else {
            if let current = selectedPaneID { sidebar.select(current, notify: false) }
            return
        }
        guard pane.id != selectedPaneID else { return }
        selectedPaneID = pane.id
        titleLabel.stringValue = pane.title
        let fields = ModuleFieldsView(width: detailWidth, services: services, fields: pane.fields)
        fieldsView = fields
        scroll.documentView = fields
        fields.scroll(.zero)
    }
}

/// The About tab: what this is and which version.
@MainActor
final class AboutPaneViewController: NSViewController {
    /// What this build does; files are named when a module provides file search.
    static let tagline = "A fast keyboard launcher for apps, commands and quick answers."
    static let taglineWithFiles = "A fast keyboard launcher for apps, files, commands and quick answers."

    let version: String
    let icon: NSImage?
    let nameLabel = NSTextField(labelWithString: "Monocle")
    let versionLabel = NSTextField(labelWithString: "")
    let taglineLabel: NSTextField

    init(version: String, icon: NSImage?, findsFiles: Bool = false) {
        taglineLabel = NSTextField(labelWithString: findsFiles ? AboutPaneViewController.taglineWithFiles : AboutPaneViewController.tagline)
        self.version = version
        self.icon = icon
        super.init(nibName: nil, bundle: nil)
        title = "About"
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = makePaneRoot(height: 250)
        preferredContentSize = root.frame.size

        let image = NSImageView()
        image.image = icon ?? StatusMenuController.glyph()
        image.imageScaling = .scaleProportionallyUpOrDown
        image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
        image.contentTintColor = .secondaryLabelColor
        image.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([image.widthAnchor.constraint(equalToConstant: 96), image.heightAnchor.constraint(equalToConstant: 96)])

        nameLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        versionLabel.stringValue = "Version \(version)"
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.isSelectable = true
        taglineLabel.alignment = .center

        let stack = NSStackView(views: [image, nameLabel, versionLabel, taglineLabel])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(12, after: image)
        stack.setCustomSpacing(14, after: versionLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
        ])
        view = root
    }
}
