import Foundation
import MonocleCore
import RunningAppsKit

/// The module's user-visible settings (`Settings.modules["RunningApps"]`).
public struct RunningAppsOptions: Codable, Equatable, Sendable {
    /// Off: the keywords and the two commands disappear. The running indicator keeps working.
    public var enabled = true
    /// Also list menu-bar apps (apps without a Dock icon) under the keywords.
    public var includeMenuBarApps = false
    /// Bundle identifiers "Quit All Other Apps" leaves running, besides Finder and Monocle.
    public var keepRunning: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey { case enabled, includeMenuBarApps, keepRunning }

    /// Tolerant: a missing or mistyped key keeps its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
        includeMenuBarApps = (try? c.decode(Bool.self, forKey: .includeMenuBarApps)) ?? false
        keepRunning = RunningAppsOptions.cleaned((try? c.decode([String].self, forKey: .keepRunning)) ?? [])
    }

    /// Trimmed, without blanks or repeats (compared case-insensitively), order kept.
    public static func cleaned(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.compactMap { raw in
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, seen.insert(id.lowercased()).inserted else { return nil }
            return id
        }
    }
}

/// The two commands that act on every app but the one in use.
enum RunningAppsCommand: String, CaseIterable {
    case quitAllOthers
    case hideOthers

    var title: String {
        switch self {
        case .quitAllOthers: return "Quit All Other Apps"
        case .hideOthers: return "Hide Others"
        }
    }

    var symbol: String {
        switch self {
        case .quitAllOthers: return "xmark.circle"
        case .hideOthers: return "eye.slash"
        }
    }
}

/// Running apps under the keywords "running", "quit" and "switch", most recently used first,
/// plus the commands "Quit All Other Apps" and "Hide Others". Answers from
/// `RunningAppsModel.snapshot`, which workspace events keep current, so the keystroke path
/// does no system call.
///
/// **Without a keyword** only the two commands answer, and only to the start of their own
/// names, from two letters on ("hi", "hide o", "quit a"): never to scattered letters, and not
/// to a later word such as "others" or "all" (`commandAnswers`). Under "running" and "quit"
/// the user has asked for these rows, and the engine's looser matching applies.
///
/// **None of the three is exclusive.** A System Settings page is called Switch Control, a file
/// may be called "Running Log" or "Quit Plan", and "quit smoking" is something to search the web
/// for: everyone else still answers the text as typed, and the running apps are pinned above
/// those rows (`PinLevel.answer`), since the keyword asked for them.
///
/// **Under "quit" Return quits** the selected app (`RunningAppsActions`), so each row says so
/// in its subtitle ("Return quits Safari").
///
/// The provider is also the module's `RunningAppsService`.
@MainActor
public final class RunningAppsProvider: Provider, RunningAppsService {
    public static let providerID: ProviderID = "runningApps"
    /// A row for one running app. Owned by this module (Switch To is its default action).
    public static let appKind: ItemKind = "runningApp"
    /// "Quit All Other Apps" and "Hide Others".
    public static let commandKind: ItemKind = "runningAppsCommand"

    public static let runningKeyword = ProviderKeyword(prefix: "running", requiresSpace: true, exclusive: false,
                                                       title: "Running Apps")
    public static let quitKeyword = ProviderKeyword(prefix: "quit", requiresSpace: true, exclusive: false,
                                                    title: "Quit an App")
    public static let switchKeyword = ProviderKeyword(prefix: "switch", requiresSpace: true, exclusive: false,
                                                      title: "Switch to an App")

    public let id = RunningAppsProvider.providerID

    /// Builds the model from the configuration the provider hands it. The app's composition
    /// code passes the NSWorkspace-backed source and control; tests pass fakes. Called once,
    /// from `start(host:)`, never from `register`.
    public typealias ModelFactory = @MainActor (RunningAppsModel.Configuration) -> RunningAppsModel
    /// Runs a full re-read of the running-app list off the keystroke path.
    public typealias ResyncScheduler = @MainActor (@escaping @Sendable () -> Void) -> Void

    private let makeModel: ModelFactory
    private let scheduleResync: ResyncScheduler
    private let launcherBundleID: String?
    private let readOptions: @MainActor () -> RunningAppsOptions

    public private(set) var model: RunningAppsModel?
    public private(set) var options: RunningAppsOptions
    private weak var host: (any ProviderHost)?

    // The index: rebuilt when the snapshot's generation or the options change.
    private struct Entry {
        var app: RunningApp
        var item: Item
        /// The same row as listed under "quit": its subtitle leads with what Return does there.
        var quitItem: Item
    }
    private var entries: [Entry] = []
    private var entryByKey: [String: Int] = [:]
    private var engine = MatchEngine(config: .apps)
    private var commandEngine = MatchEngine(config: .apps, names: RunningAppsCommand.allCases.map(\.title))
    private var commandItems: [Item] = []
    private var currentPID: Int32?
    private var builtGeneration: UInt64?
    private var hits: [Hit] = []

    private var listeners: [(token: Int, handler: @MainActor () -> Void)] = []
    private var nextToken = 0
    private var lastResync: Date?
    /// How long a full re-read stays fresh enough not to be repeated when a keyword is typed.
    static let resyncInterval: TimeInterval = 2
    /// Full re-reads asked for so far (tests).
    private(set) var resyncCount = 0

    public init(options: @escaping @MainActor () -> RunningAppsOptions = { RunningAppsOptions() },
                launcherBundleID: String? = nil,
                scheduleResync: @escaping ResyncScheduler = { work in DispatchQueue.global(qos: .userInitiated).async(execute: work) },
                makeModel: @escaping ModelFactory) {
        self.readOptions = options
        self.options = options()
        self.launcherBundleID = launcherBundleID
        self.scheduleResync = scheduleResync
        self.makeModel = makeModel
        hits.reserveCapacity(MatchEngine.topK)
    }

    // MARK: Provider

    public var keywords: [ProviderKeyword] {
        options.enabled ? [RunningAppsProvider.runningKeyword, RunningAppsProvider.quitKeyword, RunningAppsProvider.switchKeyword] : []
    }

    public var status: ProviderStatus {
        syncIndex()
        return ProviderStatus(itemCount: entries.count, message: "\(entries.count) running apps")
    }

    public func start(host: any ProviderHost) {
        self.host = host
        guard model == nil else { return }
        options = readOptions()
        var configuration = RunningAppsModel.Configuration()
        configuration.launcherBundleID = launcherBundleID
        configuration.userExcludedBundleIDs = Set(options.keepRunning)
        let model = makeModel(configuration)
        self.model = model
        lastResync = host.clock.now()          // creating the model read the full list
        model.setChangeHandler { [weak self] in
            Task { @MainActor [weak self] in self?.modelDidChange() }
        }
        modelDidChange()
    }

    public func stop() {
        model?.setChangeHandler(nil)
        model?.stop()
    }

    public func reindex() { resync() }

    public func query(_ query: Query, into results: inout [Candidate]) {
        guard options.enabled, model != nil else { return }
        syncIndex()
        let text = query.text
        guard let keyword = query.keyword, let mode = Mode(keyword) else {
            // No keyword: only the commands answer, to the start of their names. Installed apps
            // are MonocleApps' rows.
            for (slot, command) in RunningAppsCommand.allCases.enumerated()
            where RunningAppsProvider.commandAnswers(command, to: text) {
                // The engine's number for a name prefix, so the row ties with an application
                // whose name starts the same way (and the application is first).
                let score = commandEngine.score(text, slot: slot) ?? ScoreScale.prefixMatch(queryLength: text.utf8.count)
                results.append(Candidate(item: commandItems[slot], score: score))
            }
            return
        }
        // A keyword that is not exclusive lets every other provider answer the text as typed;
        // the rows the keyword asked for stay above those.
        let pin = keyword.exclusive ? PinLevel.none : PinLevel.answer
        if text.isEmpty {
            refreshIfStale()
            // Everything, most recently used first. Under "switch" the app already in front goes
            // last, so Return goes to the previous app, as Command-Tab does.
            let n = entries.count
            for (i, e) in entries.enumerated() {
                var place = i
                if mode == .switchTo, let current = currentPID, n > 1, entries[0].app.pid == current {
                    place = i == 0 ? n - 1 : i - 1
                }
                results.append(Candidate(item: item(e, in: mode), score: 0, pin: pin, tieBreak: Int32(max(0, 0xFFFF - place))))
            }
            for c in mode.commands { results.append(Candidate(item: commandItems[c.slot], score: 0, pin: pin)) }
            return
        }
        _ = engine.query(text, into: &hits)
        for h in hits {
            results.append(Candidate(item: item(entries[h.id], in: mode), score: h.score, pin: pin,
                                     tieBreak: TieBreak.value(provider: engine.priority(of: h.id) ?? 0)))
        }
        for c in mode.commands {
            if let score = commandEngine.score(text, slot: c.slot) {
                results.append(Candidate(item: commandItems[c.slot], score: score, pin: pin))
            }
        }
    }

    /// Whether a command answers `text` typed without a keyword: the text, from two letters on,
    /// is the start of the command's title (case and extra spaces aside). Deliberately not the
    /// engine's subsequence matching, under which "the", "hot" and "her" found Hide Others, and
    /// not later words either: "all" and "others" are not what these commands are called.
    static func commandAnswers(_ command: RunningAppsCommand, to text: String) -> Bool {
        let typed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        return typed.utf8.count >= 2 && command.title.lowercased().hasPrefix(typed)
    }

    /// The row as shown under a keyword. Under "quit" Return quits the app, and the row says so.
    private func item(_ entry: Entry, in mode: Mode) -> Item {
        mode == .quit ? entry.quitItem : entry.item
    }

    public func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, model != nil else { return nil }
        syncIndex()
        if let i = entryByKey[id.key] { return entries[i].item }
        return commandItems.first { $0.id == id }
    }

    // MARK: RunningAppsService

    public func isRunning(bundleID: String) -> Bool { model?.snapshot.isRunning(bundleID: bundleID) ?? false }
    public func isRunning(bundlePath: String) -> Bool { model?.snapshot.isRunning(bundlePath: bundlePath) ?? false }
    public var generation: UInt64 { model?.snapshot.generation ?? 0 }

    @discardableResult
    public func addChangeListener(_ handler: @escaping @MainActor () -> Void) -> Int {
        nextToken += 1
        listeners.append((nextToken, handler))
        return nextToken
    }

    public func removeChangeListener(_ token: Int) { listeners.removeAll { $0.token == token } }

    // MARK: For the actions

    /// The running app behind a row, as the model sees it now; nil once it has quit.
    func liveApp(for item: Item) -> RunningApp? {
        guard item.id.provider == id, let model else { return nil }
        syncIndex()
        guard let i = entryByKey[item.id.key] else { return nil }
        let indexed = entries[i].app
        guard let live = model.snapshot.app(pid: indexed.pid), live.isSameProcess(as: indexed) else { return nil }
        return live
    }

    static func command(for item: Item) -> RunningAppsCommand? {
        guard item.kind == commandKind, item.id.provider == providerID else { return nil }
        return RunningAppsCommand(rawValue: item.id.key)
    }

    /// The keyword a typed text starts with, if it is one of ours.
    static func keyword(inTypedText raw: String) -> ProviderKeyword? {
        [runningKeyword, quitKeyword, switchKeyword].first { QueryRouter.strip($0, from: raw) != nil }
    }

    // MARK: Changes

    /// Called by the module when settings changed.
    func optionsDidChange() {
        let new = readOptions()
        guard new != options else { return }
        let keywordsChanged = new.enabled != options.enabled
        options = new
        model?.setUserExcludedBundleIDs(Set(new.keepRunning))
        builtGeneration = nil
        if keywordsChanged { host?.keywordsDidChange(id) }
        host?.indexDidChange(id)
    }

    /// Re-reads the full list in the background (about 4 ms with the real source). The model
    /// reports any difference through its change handler.
    func resync() {
        guard let model else { return }
        lastResync = host?.clock.now()
        resyncCount += 1
        scheduleResync { model.resync() }
    }

    /// The launcher was just shown: launches and quits the system never posted are picked up
    /// before the user reads the list (the kit's advice). The re-read runs in the background.
    public func launcherDidShow() { refreshIfStale() }

    /// Re-reads the list unless it was read within the last `resyncInterval`. Called when the
    /// launcher is shown and when a keyword is typed with nothing after it (the panel may have
    /// been open for a while by then).
    private func refreshIfStale() {
        guard let now = host?.clock.now() else { return }
        if let last = lastResync, now.timeIntervalSince(last) < RunningAppsProvider.resyncInterval { return }
        resync()
    }

    private func modelDidChange() {
        guard let model, model.snapshot.generation != builtGeneration else { return }
        syncIndex()
        host?.prewarmIcons(entries.map(\.item.icon))
        host?.indexDidChange(id)
        for l in listeners { l.handler() }
    }

    private func syncIndex() {
        guard let model else { return }
        let snapshot = model.snapshot
        guard snapshot.generation != builtGeneration else { return }
        builtGeneration = snapshot.generation
        let view = snapshot.view(includeAccessory: options.includeMenuBarApps)
        currentPID = snapshot.mostRecent?.pid
        entries.removeAll(keepingCapacity: true)
        entryByKey.removeAll(keepingCapacity: true)
        for app in view.apps {
            var key = RunningAppsProvider.stableKey(for: app)
            if entryByKey[key] != nil { key += "#\(app.pid)" }      // a second instance of the same app
            entryByKey[key] = entries.count
            let item = makeItem(app, key: key)
            var quitItem = item
            quitItem.subtitle = RunningAppsText.quitSubtitle(name: app.name, notes: notes(for: app))
            entries.append(Entry(app: app, item: item, quitItem: quitItem))
        }
        engine.build(names: entries.map(\.item.title),
                     priorities: entries.indices.map { UInt16(max(0, 0xFFFF - $0)) })
        commandItems = RunningAppsCommand.allCases.map { makeItem($0, model: model) }
    }

    /// Durable across relaunches of the app: the bundle identifier, else the bundle's path.
    static func stableKey(for app: RunningApp) -> String {
        if let id = app.bundleID, !id.isEmpty { return id.lowercased() }
        if let url = app.bundleURL, url.isFileURL { return url.path }
        return "pid:\(app.pid)"
    }

    /// What is worth saying about a running app besides that it runs.
    private func notes(for app: RunningApp) -> [String] {
        var notes: [String] = []
        if app.pid == currentPID { notes.append("Current app") }
        if app.isHidden { notes.append("Hidden") }
        if app.activationPolicy == .accessory { notes.append("Menu bar app") }
        return notes
    }

    private func makeItem(_ app: RunningApp, key: String) -> Item {
        let notes = notes(for: app)
        let fileURL = app.bundleURL.flatMap { $0.isFileURL ? $0 : nil }
        return Item(id: ItemID(provider: id, key: key), kind: RunningAppsProvider.appKind, title: app.name,
                    subtitle: notes.isEmpty ? "Running" : notes.joined(separator: " · "),
                    icon: fileURL.map { .fileIcon(path: $0.path) } ?? .symbol("app.dashed"),
                    payload: fileURL.map { .file($0) } ?? .none)
    }

    private func makeItem(_ command: RunningAppsCommand, model: RunningAppsModel) -> Item {
        let subtitle: String
        switch command {
        case .quitAllOthers: subtitle = RunningAppsText.quitAllSummary(model.prepare(.quitAllOthers))
        case .hideOthers: subtitle = RunningAppsText.hideOthersSummary(model.prepare(.hideOthers))
        }
        return Item(id: ItemID(provider: id, key: command.rawValue), kind: RunningAppsProvider.commandKind,
                    title: command.title, subtitle: subtitle, icon: .symbol(command.symbol))
    }

    /// What a keyword lists.
    enum Mode {
        case running, quit, switchTo

        init?(_ keyword: ProviderKeyword) {
            switch keyword.prefix.lowercased() {
            case RunningAppsProvider.runningKeyword.prefix: self = .running
            case RunningAppsProvider.quitKeyword.prefix: self = .quit
            case RunningAppsProvider.switchKeyword.prefix: self = .switchTo
            default: return nil
            }
        }

        var commands: [(command: RunningAppsCommand, slot: Int)] {
            switch self {
            case .running: return [(.quitAllOthers, 0), (.hideOthers, 1)]
            case .quit: return [(.quitAllOthers, 0)]
            case .switchTo: return []
            }
        }
    }
}

/// The wording of subtitles, confirmations and failures, in one place.
enum RunningAppsText {
    /// "A", "A and B", "A, B and C", "A, B, C and 4 more".
    static func list(_ names: [String], limit: Int = 4) -> String {
        guard names.count > 1 else { return names.first ?? "" }
        if names.count <= limit {
            return names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        }
        let shown = max(1, limit - 1)
        return names.prefix(shown).joined(separator: ", ") + " and \(names.count - shown) more"
    }

    static func apps(_ n: Int) -> String { n == 1 ? "1 app" : "\(n) apps" }

    /// A running app's subtitle under the "quit" keyword, where Return quits it:
    /// "Return quits Safari · Current app".
    static func quitSubtitle(name: String, notes: [String]) -> String {
        (["Return quits \(name)"] + notes).joined(separator: " · ")
    }

    /// The Force Quit question, in the system's own words (the Force Quit window). MonocleActions
    /// asks the same of an application row; an integration test holds the two together.
    static func forceQuitQuestion(name: String) -> String { "Do you want to force “\(name)” to quit?" }
    static let forceQuitDetail = "You will lose any unsaved changes."

    /// A folder as subtitles show it: the home folder as "~".
    static func abbreviated(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// The apps a quit-all plan leaves open, the one in use first.
    static func staying(_ plan: PreparedAction) -> [String] {
        (plan.kept.map { [$0.name] } ?? []) + plan.spared.map(\.app.name)
    }

    static func quitAllSummary(_ plan: PreparedAction) -> String {
        guard !plan.targets.isEmpty else { return "No other apps to quit" }
        let staying = staying(plan)
        return "Quits " + apps(plan.targets.count) + (staying.isEmpty ? "" : " · Keeps " + list(staying, limit: 3))
    }

    static func hideOthersSummary(_ plan: PreparedAction) -> String {
        guard !plan.targets.isEmpty else { return "No other apps to hide" }
        return "Hides " + apps(plan.targets.count) + (plan.kept.map { " · Keeps \($0.name)" } ?? "")
    }

    /// The question of the confirmation: exactly the apps that will be asked to quit.
    static func quitAllQuestion(_ plan: PreparedAction) -> String {
        "Quit " + list(plan.targets.map(\.name)) + "?"
    }

    /// The line under the question: what stays open. nil when nothing does.
    static func quitAllDetail(_ plan: PreparedAction) -> String? {
        let staying = staying(plan)
        guard !staying.isEmpty else { return nil }
        return list(staying, limit: 3) + (staying.count == 1 ? " stays open." : " stay open.")
    }

    /// The button that goes ahead: "Quit 3 Apps".
    static func quitAllButton(_ plan: PreparedAction) -> String {
        plan.targets.count == 1 ? "Quit 1 App" : "Quit \(plan.targets.count) Apps"
    }
}
