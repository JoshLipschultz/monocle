import Foundation

/// The entry point every feature module exposes. The app's composition root
/// lists every module once and calls `register`; a stub's `register` does
/// nothing, and filling the module in later needs no change outside its folder.
///
/// Registration happens once at launch, in the order of the list, before any
/// provider is started. Do not look up another module's service inside
/// `register` (it may not be registered yet): keep the registrar and look the
/// service up when it is first needed.
public protocol MonocleModule {
    static var moduleName: String { get }
    @MainActor static func register(in registrar: ModuleRegistrar)
}

/// An extra command in the status-bar menu.
public struct MenuCommand {
    public var title: String
    /// Asked each time the menu opens: true draws a tick (an on/off switch such as "Clipboard History"). nil: no tick.
    public var isChecked: (@MainActor () -> Bool)?
    public var run: @MainActor () -> Void
    public init(title: String, isChecked: (@MainActor () -> Bool)? = nil, run: @escaping @MainActor () -> Void) {
        self.title = title
        self.isChecked = isChecked
        self.run = run
    }
}

/// A page of the Index & Keywords window (SPEC 16, 18).
public enum IndexKeywordsPage: String, Sendable, CaseIterable {
    /// The file index: its switch and folders.
    case folders
    /// The search engines' table.
    case searchEngines
    /// Every feature keyword in one table (`KeywordCatalog`).
    case keywords
}

/// Opens the settings windows. Registered by MonocleSettingsUI. The status
/// menu's "Settings…" and Command-comma in the panel call `showSettings`;
/// the status menu's "Index & Keywords…" and Option-Command-I in the panel call
/// `showIndexAndKeywords(page:)`.
@MainActor
public protocol SettingsPresenter: AnyObject {
    func showSettings()
    /// The file index's settings. Kept for presenters written before the Index & Keywords
    /// window; `showIndexAndKeywords(page:)` falls back to it.
    func showIndexManagement()
    /// The Index & Keywords window (Folders, Search Engines, Keywords), on `page`, or on the
    /// page it showed last when `page` is nil. Brought to the front and made key; the app is
    /// activated for it. The default calls `showIndexManagement()`.
    func showIndexAndKeywords(page: IndexKeywordsPage?)
    /// The status menu's "About Monocle". A presenter without an About page shows its settings.
    func showAbout()
    /// The first launch (no settings file yet): the page with the shortcut and the theme, saying
    /// which shortcut opens the launcher, and, when a module publishes an `IndexStatusSource`, a
    /// second step that offers file search and the folders to look in (nothing is read, and
    /// macOS asks for nothing, before the user clicks Done there). A presenter without such
    /// pages shows its settings.
    func showWelcome()
}

public extension SettingsPresenter {
    func showIndexAndKeywords(page: IndexKeywordsPage?) { showIndexManagement() }
    func showAbout() { showSettings() }
    func showWelcome() { showSettings() }
}

/// The question a settings button asks before it acts (`SettingsField.confirmation`): a button
/// that deletes or resets something. The settings window shows it as an alert on the window,
/// with `button` and Cancel; the field's `set` runs only when the user goes ahead.
public struct SettingsConfirmation: Equatable, Sendable {
    /// The question ("Clear the clipboard history?").
    public var message: String
    /// What will be lost or changed ("All 12 items will be deleted. You can’t undo this.").
    public var detail: String
    /// The button that goes ahead ("Clear History").
    public var button: String
    /// What is removed cannot be got back: the alert is shown as critical (as `Action.losesData`).
    public var losesData: Bool

    public init(message: String, detail: String, button: String, losesData: Bool = false) {
        self.message = message
        self.detail = detail
        self.button = button
        self.losesData = losesData
    }
}

/// One control of a module's settings page. Plain data and two closures, so
/// MonocleCore needs no AppKit and MonocleSettingsUI needs no knowledge of the
/// module: it draws the native control for `kind`, shows `get()`, and calls
/// `set` when the user changes it (changes apply immediately; no Save button).
public struct SettingsField: Identifiable {
    public enum Kind: Equatable, Sendable {
        /// A checkbox or switch. Value: `.bool`.
        case toggle
        /// A one-line text field. Value: `.string`.
        case text(placeholder: String)
        /// A number with a stepper. Value: `.number`.
        case number(min: Double, max: Double, step: Double)
        /// A pop-up button. Value: `.string`, one of the options.
        case choice([String])
        /// An editable table of text cells (a keyword table). Value: `.array` of rows, each an `.array` of `.string`, one per column.
        case table(columns: [String])
        /// A push button ("Update Now"). `set(.null)` is called when it is pressed; `get` is not
        /// shown. A button that deletes or resets something sets `SettingsField.confirmation`:
        /// the window asks first and calls `set` only on a yes.
        case button(title: String)
        /// One application, shown with its icon and name and a Choose… button over an open panel
        /// on the Applications folder. Value: `.string`, the path of the application bundle, or
        /// "" for none, in which case `placeholder` is shown ("Terminal", the default).
        case application(placeholder: String)
        /// A list of applications, each with its icon and name, with plus and minus under the
        /// list (the plus runs the same open panel). Value: `.array` of `.string`, the bundle
        /// identifiers. An identifier with no application installed is listed as it is written.
        case applicationList
        /// Read-only text. Value: `.string`.
        case info
        /// A global shortcut, drawn as the shortcut recorder of Settings > General with a clear
        /// button. Value: a `HotkeyChord` encoded as JSON (`JSONValue(encoding:)`), or `.null` for
        /// none (the clear button writes `.null`). While it records, every Monocle shortcut is
        /// paused (`HotkeyStatusSource.suspend()`), so the chord being typed reaches it.
        /// `SettingsField.refuse` says why a chord cannot be used; `help` is drawn red while
        /// `SettingsField.isProblem` is true.
        case hotkey
    }
    public var id: String
    public var label: String
    /// One line under the control, or empty.
    public var help: String
    public var kind: Kind
    /// For a `.button` that deletes or resets something: the question asked before `set` runs.
    /// Read when the button is pressed, so it can count what is about to go. nil: no question.
    public var confirmation: SettingsConfirmation?
    /// For a `.table`: the columns whose cells hold several lines (a prompt template). Their
    /// editor grows with the text and Option-Return starts a new line.
    public var multilineColumns: Set<Int>
    /// For a `.table`: the columns whose cells are one of fixed choices (a template's Assistant),
    /// drawn as pop-up menus. A new row starts on each column's first choice.
    public var choiceColumns: [Int: [String]]
    /// For a `.hotkey`: why a recorded chord cannot be used, in a sentence, or nil to take it.
    public var refuse: (@MainActor (HotkeyChord) -> String?)?
    /// `help` says what went wrong (drawn red), for a `.hotkey` that could not be registered.
    public var isProblem: Bool
    public var get: @MainActor () -> JSONValue
    public var set: @MainActor (JSONValue) -> Void

    public init(id: String, label: String, help: String = "", kind: Kind, confirmation: SettingsConfirmation? = nil,
                multilineColumns: Set<Int> = [], choiceColumns: [Int: [String]] = [:],
                refuse: (@MainActor (HotkeyChord) -> String?)? = nil, isProblem: Bool = false,
                get: @escaping @MainActor () -> JSONValue, set: @escaping @MainActor (JSONValue) -> Void = { _ in }) {
        self.refuse = refuse
        self.isProblem = isProblem
        self.id = id
        self.label = label
        self.help = help
        self.kind = kind
        self.confirmation = confirmation
        self.multilineColumns = multilineColumns
        self.choiceColumns = choiceColumns
        self.get = get
        self.set = set
    }
}

/// A page of the settings window contributed by a module
/// (`registrar.add(settingsPane:)`). MonocleSettingsUI lists the modules' pages
/// in the sidebar of one tab ("Features"), in registration order: a toolbar tab
/// each would not fit the toolbar. `fields` is asked again each time the page
/// is shown, after every `set`, and when the module calls
/// `registrar.settingsPaneDidChange(id)`, so a field can appear or change with
/// the state.
public struct SettingsPane: Identifiable {
    /// The module's name.
    public var id: String
    public var title: String
    /// SF Symbol shown next to the title in the list of pages.
    public var symbol: String
    public var fields: @MainActor () -> [SettingsField]

    public init(id: String, title: String, symbol: String, fields: @escaping @MainActor () -> [SettingsField]) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.fields = fields
    }
}

public struct IndexFolderStatus: Sendable, Equatable {
    /// The folder exactly as it is written in `Settings.indexedFolders` ("~/Desktop"), so the
    /// index window can join the two lists by string equality.
    public var path: String
    public var entryCount: Int
    /// macOS refused access (the folder is skipped and shown as such).
    public var accessDenied: Bool
    public var isScanning: Bool
    public var lastScan: Date?
    /// Why nothing, or not everything, is indexed for this folder, in a few plain words the
    /// index window shows in the folder's row ("Folder not found", "Listed twice"). nil when
    /// there is nothing to say; a refused folder sets `accessDenied` instead.
    public var problem: String?
    /// The folder is in `Settings.exclusions.excludedFolders`, or inside one, so it is not read
    /// (SPEC 22). `problem` then says so in words; this is what code branches on.
    public var isExcluded: Bool
    public init(path: String, entryCount: Int, accessDenied: Bool = false, isScanning: Bool = false, lastScan: Date? = nil,
                problem: String? = nil, isExcluded: Bool = false) {
        self.isExcluded = isExcluded
        self.path = path
        self.entryCount = entryCount
        self.accessDenied = accessDenied
        self.isScanning = isScanning
        self.lastScan = lastScan
        self.problem = problem
    }
}

/// Per-folder index state for the index management window. Registered by MonocleFiles.
@MainActor
public protocol IndexStatusSource: AnyObject {
    /// One entry per folder in `Settings.indexedFolders`, in that order. Empty while file
    /// search is switched off.
    var indexFolders: [IndexFolderStatus] { get }
    func rescan()
    /// File search is switched on. While it is off the index reads none of the folders (so
    /// macOS has asked for nothing yet) and `indexFolders` is empty. The default is true, for
    /// an index without a switch.
    var isEnabled: Bool { get }
    /// Switches file search on or off, for the index window and the first-run step. Turning it
    /// on is the moment the folders are first read, and so the moment macOS may ask for access
    /// to them. The index keeps the choice (MonocleFiles: `Settings.modules["Files"].enabled`)
    /// and reports the change through `onChange`. The default does nothing.
    func setEnabled(_ enabled: Bool)
    /// Called on the main actor whenever `indexFolders` changed (a count, a scan
    /// starting or ending, access denied). One listener: the index window sets
    /// it when it opens and clears it when it closes.
    var onChange: (@MainActor () -> Void)? { get set }
}

public extension IndexStatusSource {
    var isEnabled: Bool { true }
    func setEnabled(_ enabled: Bool) {}
}

/// Cached daily reference rates. Registered by MonocleCurrency, read by MonocleCalc.
@MainActor
public protocol CurrencyRateSource: AnyObject {
    /// Units of `to` per one unit of `from` (ISO 4217 codes), or nil when unknown. Never blocks: cached data only.
    func rate(from: String, to: String) -> Double?
    var ratesDate: Date? { get }
    var knownCurrencies: [String] { get }
}

/// Says whether a text reads as maths. Provided by MonocleCalc; MonocleWebSearch asks it, so
/// that no "Search the web for …" row is offered under a sum, a conversion or a number in
/// scientific notation while it is being typed ("1e3", "5 km", "sqrt(2", "100 usd in",
/// "50% off"), whether or not the calculator has an answer for it yet.
@MainActor
public protocol MathsDetecting: AnyObject {
    /// True when the calculator takes `text` (the field as typed, trimmed) for maths: it
    /// starts like an expression, has a digit in it, and every word is one the calculator
    /// knows. False for ordinary text ("safari", "3d printer"), and while the calculator is
    /// switched off. Cheap: one pass over the text, inside the keystroke.
    func readsAsMaths(_ text: String) -> Bool
}

/// The theme list for a settings window. Provided by the app (MonocleUI's theme store).
@MainActor
public protocol ThemeCatalog: AnyObject {
    var themeNames: [String] { get }
    /// Problems found while loading theme files, one line each.
    var themeProblems: [String] { get }
}

/// Hotkey state for a settings window. Provided by the app. To CHANGE the
/// hotkey, write `settings.hotkey` through the `SettingsStore`; the app
/// observes it and re-registers. If the new chord cannot be registered the app
/// goes back to the previous one and `lastFailure` says so.
@MainActor
public protocol HotkeyStatusSource: AnyObject {
    var activeChord: HotkeyChord? { get }
    /// Presses delivered to this process. 0 with an active chord means "registered, never arrived".
    var pressCount: Int { get }
    var statusLine: String { get }
    /// Why the last requested chord is not the active one, or nil.
    var lastFailure: String? { get }
    /// Releases the live hotkey while a recorder control is listening for a new
    /// chord (otherwise pressing the current chord would toggle the launcher).
    func suspend()
    /// Registers the chord that was active before `suspend()` again. Harmless without a `suspend`.
    /// Both pause and restore every Monocle shortcut, the Clipboard History one included, so
    /// either recorder hears either chord.
    func resume()
    /// The Clipboard History shortcut that is registered (or paused while a recorder listens), if any.
    var clipboardHotkeyChord: HotkeyChord? { get }
    /// What is wrong with the Clipboard History shortcut, in plain words: it could not be
    /// registered, or it is also a system shortcut. nil when it is fine, off or not wanted.
    var clipboardHotkeyProblem: String? { get }
}

public extension HotkeyStatusSource {
    var clipboardHotkeyChord: HotkeyChord? { nil }
    var clipboardHotkeyProblem: String? { nil }
}

/// The clipboard history as the app's second shortcut needs it. Registered by MonocleClipboard.
@MainActor
public protocol ClipboardHistorySource: AnyObject {
    /// The history is on (Settings > Features > Clipboard History). The shortcut is registered only then.
    var isEnabled: Bool { get }
    /// The search scope the shortcut opens the launcher in: the clipboard provider alone, as if
    /// its keyword and a space had been typed, with the field empty for filtering.
    var scope: SearchScope { get }
    /// Called when the app's view of the shortcut changed (registered, refused, failed), so the
    /// settings page can show it.
    func hotkeyStatusDidChange()
}

/// Handed to every module at launch: what a module can read, and where it plugs things in.
@MainActor
public final class ModuleRegistrar {
    public let storage: StorageRoot
    public let settings: SettingsStore
    public let clock: any MonocleClock
    public let actions = ActionRegistry()

    public private(set) var providers: [any Provider] = []
    public private(set) var ranker: (any Ranker)?
    public private(set) var menuCommands: [MenuCommand] = []
    public private(set) var settingsPresenter: (any SettingsPresenter)?
    public private(set) var settingsPanes: [SettingsPane] = []
    /// Ranks for kinds a module minted (see `setKindRank`). The app copies them into the pipeline.
    public private(set) var kindRanks: [ItemKind: Int] = [:]
    public private(set) var registeredModules: [String] = []
    /// Every keyword the registered providers declare, with the user's changes, and the way to
    /// change them (the Keywords page of the Index & Keywords window).
    public private(set) lazy var keywordCatalog: KeywordCatalog = {
        let catalog = KeywordCatalog(providers: { [unowned self] in self.providers }, settings: settings, abbreviations: abbreviations)
        // Looked up when an abbreviation is checked, by which time the calculator has registered.
        catalog.readsAsMaths = { [unowned self] in self.service(MathsDetecting.self)?.readsAsMaths($0) ?? false }
        return catalog
    }()
    /// The hand-assigned abbreviations (SPEC 24), in `<storage>/abbreviations.json`: read by the
    /// pipeline on each keystroke, changed through `keywordCatalog`.
    public private(set) lazy var abbreviations = AbbreviationStore(file: AbbreviationStore.file(in: storage))
    private var services: [ObjectIdentifier: Any] = [:]
    private var reindexHandlers: [@MainActor () -> Void] = []
    private var startHandlers: [@MainActor () -> Void] = []
    private var stopHandlers: [@MainActor () -> Void] = []
    private var paneObservers: [(token: Int, handler: @MainActor (String) -> Void)] = []
    private var nextPaneObserver = 0

    public init(storage: StorageRoot, settings: SettingsStore, clock: any MonocleClock = SystemClock()) {
        self.storage = storage
        self.settings = settings
        self.clock = clock
    }

    /// Calls `register` on each module, in order.
    public func register(modules: [any MonocleModule.Type]) {
        for m in modules {
            m.register(in: self)
            registeredModules.append(m.moduleName)
        }
    }

    /// Adds a source of result rows. Its `start(host:)` is called by the app after all modules registered.
    public func add(provider: any Provider) {
        precondition(!providers.contains { $0.id == provider.id }, "provider id \(provider.id) registered twice")
        providers.append(provider)
    }

    /// Adds actions for some item kinds. Shorthand for `actions.register`.
    public func add(actions provider: any ActionProvider, for kinds: [ItemKind], priority: Int = 0) {
        actions.register(provider, for: kinds, priority: priority)
    }

    /// Adds a source of Instant Send's send actions (SPEC 20). Shorthand for `actions.registerSubjectTargets`.
    public func add(subjectTargets provider: any SubjectTargetProvider) {
        actions.registerSubjectTargets(provider)
    }

    /// Installs the ranker (learned abbreviations and usage). Only one module may do this.
    public func setRanker(_ ranker: any Ranker) {
        precondition(self.ranker == nil, "a ranker is already registered")
        self.ranker = ranker
    }

    public func setSettingsPresenter(_ presenter: any SettingsPresenter) { settingsPresenter = presenter }

    /// Adds a page to the settings window. The module keeps its values wherever
    /// it likes; `settings.update { $0.setModuleSettings("Name", value) }` puts
    /// them in settings.json under "modules".
    public func add(settingsPane: SettingsPane) {
        precondition(!settingsPanes.contains { $0.id == settingsPane.id }, "settings pane \(settingsPane.id) registered twice")
        settingsPanes.append(settingsPane)
    }

    public func add(menuCommand: MenuCommand) { menuCommands.append(menuCommand) }

    /// What a module's settings page shows changed without the user touching the page (a
    /// background update finished, a command failed, a status line changed). If the page is
    /// on screen the settings window asks it for its fields again; otherwise nothing happens.
    /// Cheap to call, and not needed after a field's own `set`: the window re-reads then anyway.
    public func settingsPaneDidChange(_ id: String) {
        for observer in paneObservers { observer.handler(id) }
    }

    /// For the settings window: hear about `settingsPaneDidChange` while it is open. Returns
    /// a token for `removeSettingsPaneObserver`.
    @discardableResult
    public func observeSettingsPanes(_ handler: @escaping @MainActor (String) -> Void) -> Int {
        nextPaneObserver += 1
        paneObservers.append((nextPaneObserver, handler))
        return nextPaneObserver
    }

    public func removeSettingsPaneObserver(_ token: Int) {
        paneObservers.removeAll { $0.token == token }
    }

    /// Where rows of a kind stand among equal scores: lower is earlier. The
    /// built-in kinds are app 0, calculation 1, text 2, action 3, clipboard 5,
    /// webSearch 6, folder 20, file 21; a kind without a rank gets 10.
    public func setKindRank(_ rank: Int, for kind: ItemKind) { kindRanks[kind] = rank }

    /// The dimmed trailing text of rows of a kind a module minted, made only for rows on screen
    /// (see `QueryPipeline.rowDetail(for:)`). The app copies them into the pipeline.
    public private(set) var rowDetails: [ItemKind: @MainActor (Item) -> String] = [:]

    /// Gives rows of `kind` a trailing text (SPEC 19: secondary text only where it carries
    /// information): a project's branch, a notice's next step. `detail` runs when the row is
    /// drawn, at most once per visible row and redraw, never for a row that is not on screen,
    /// so it may do a little work (a project reads its branch here); it must not block.
    public func add(rowDetail detail: @escaping @MainActor (Item) -> String, for kind: ItemKind) {
        rowDetails[kind] = detail
    }

    /// The query pipeline over everything the modules registered: the providers in
    /// registration order, the ranker (a pass-through until a module installs one) and the
    /// kind ranks. The app builds its pipeline with this, and so do the tests that register
    /// every module together, so the two cannot drift apart.
    public func makePipeline(limit: Int = QueryPipeline.defaultLimit) -> QueryPipeline {
        let pipeline = QueryPipeline(providers: providers, ranker: ranker ?? PassthroughRanker(), limit: limit)
        for (kind, rank) in kindRanks { pipeline.kindRank[kind] = rank }
        pipeline.rowDetails = rowDetails
        // The user's renamed and switched-off keywords, now and whenever they change.
        pipeline.followKeywordOverrides(of: settings)
        pipeline.abbreviations = abbreviations
        // Text on its way to a sum gets no "nothing found" rows (SPEC 24).
        if let maths = service(MathsDetecting.self) { pipeline.readsAsMaths = { maths.readsAsMaths($0) } }
        return pipeline
    }

    /// Runs once at launch, after every module has registered and just before
    /// the providers are started: load a store, schedule a refresh. For modules
    /// without a provider (the ranker, the currency rates). Keep it short; do
    /// long work in the background.
    public func onStart(_ handler: @escaping @MainActor () -> Void) { startHandlers.append(handler) }

    /// Runs once at quit, after the providers were stopped: flush what is pending.
    public func onStop(_ handler: @escaping @MainActor () -> Void) { stopHandlers.append(handler) }

    /// Called by the app once, after `register(modules:)`: start handlers, then every provider's `start(host:)`.
    public func startAll(host: any ProviderHost) {
        for h in startHandlers { h() }
        for p in providers { p.start(host: host) }
    }

    /// Called by the app at quit: every provider's `stop()`, then the stop handlers.
    public func stopAll() {
        for p in providers { p.stop() }
        for h in stopHandlers { h() }
    }

    /// Runs when the user picks Reindex, after every provider's `reindex()`.
    public func onReindex(_ handler: @escaping @MainActor () -> Void) { reindexHandlers.append(handler) }

    public func reindexAll() {
        for p in providers { p.reindex() }
        for h in reindexHandlers { h() }
    }

    /// Publishes an object other modules can find by protocol, e.g.
    /// `registrar.provide(CurrencyRateSource.self, rates)`.
    public func provide<S>(_ type: S.Type, _ service: S) { services[ObjectIdentifier(type)] = service }

    /// Looks up a published service. Call this when the service is needed, not inside `register`.
    public func service<S>(_ type: S.Type) -> S? { services[ObjectIdentifier(type)] as? S }
}
