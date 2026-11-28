import XCTest
import MonocleCore
import MonocleTestSupport

// The code examples of docs/ARCHITECTURE.md, compiled and run. Module authors copy these,
// so they must build against the frozen interfaces exactly as printed. If you change one
// here, change the document too (and the other way round). Note the plain `import MonocleCore`:
// a module sees only the public interface.

// --- section 2: a provider -------------------------------------------------------------------

@MainActor
final class NotesProvider: Provider {
    let id: ProviderID = "notes"
    private var engine = MatchEngine(config: .files)
    private var items: [Item?] = []          // indexed by engine slot
    private var slotByKey: [String: Int] = [:]
    private var hits: [Hit] = []
    private weak var host: (any ProviderHost)?

    func start(host: any ProviderHost) {
        self.host = host
        // Load in the background, then install on the main actor:
        install(names: ["Budget 2026", "Meeting notes", "Reading list"], modified: [.distantPast, .distantPast, Date()])
    }

    private func install(names: [String], modified: [Date]) {
        engine.build(names: names, priorities: modified.map(TieBreak.days))
        items = names.map { Item(id: ItemID(provider: id, key: $0), kind: "note", title: $0, icon: .symbol("note.text")) }
        slotByKey = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) })
        host?.indexDidChange(id)             // once per applied batch; never moves the selected row
    }

    // Same-frame path: inside the keystroke. No I/O, no blocking.
    func query(_ query: Query, into results: inout [Candidate]) {
        _ = engine.query(query.text, into: &hits)
        for h in hits {
            guard let item = items[h.id] else { continue }
            results.append(Candidate(item: item, score: h.score,
                                     tieBreak: TieBreak.value(provider: engine.priority(of: h.id) ?? 0)))
        }
    }

    func item(for id: ItemID) -> Item? { slotByKey[id.key].flatMap { items[$0] } }

    // A learned pick the top 50 cut off comes back with its real text score.
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, let slot = slotByKey[id.key], let item = items[slot],
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: item, score: score, tieBreak: TieBreak.value(provider: engine.priority(of: slot) ?? 0))
    }
}

// --- section 5: actions ----------------------------------------------------------------------

@MainActor
final class FileActions: ActionProvider {
    func actions(for context: ActionContext) -> [Action] {
        guard let url = context.item.payload.fileURL else { return [] }
        let name = context.item.title
        var list = [
            Action(id: .open, title: "Open", icon: .symbol("arrow.up.forward.app"), isDefault: true) { ctx in
                ctx.host.open(url)               // never NSWorkspace directly
                return .dismiss
            },
            Action(id: "openWith", title: "Open With…", icon: .symbol("square.and.arrow.up")) { ctx in
                let apps = ctx.host.applications(toOpen: url)
                guard !apps.isEmpty else { return .failed("No application can open \(name)") }
                return .showActions(title: "Open \(name) with", actions: apps.map { app in
                    Action(id: ActionID(rawValue: "openWith:" + app.path), title: app.deletingPathExtension().lastPathComponent,
                           icon: .fileIcon(path: app.path)) { ctx in
                        ctx.host.open(url, withApplicationAt: app)
                        return .dismiss
                    }
                })
            },
            Action(id: "copyPath", title: "Copy Path", icon: .symbol("doc.on.doc")) { ctx in
                ctx.host.copyToPasteboard(url.path)
                return .keepOpen
            },
            Action(id: "trash", title: "Move to Trash", icon: .symbol("trash"), needsConfirmation: true,
                   confirmationMessage: "Move “\(name)” to the Trash?") { ctx in
                ctx.host.moveToTrash(url) ? .dismiss : .failed("“\(name)” could not be moved to the Trash")
            },
        ]
        if context.item.kind == .folder {
            list.append(Action(id: "browse", title: "Browse Into", icon: .symbol("folder"), countsAsPick: false) { _ in
                .setQuery(BrowseQuery.text(forFolder: url.path))
            })
        }
        return list
    }
}

/// Extras for a kind another module owns: listed after the owner's, never the default.
@MainActor
final class AppExtras: ActionProvider {
    func actions(for context: ActionContext) -> [Action] {
        guard let url = context.item.payload.fileURL else { return [] }
        var list = [Action(id: "showInfo", title: "Show Info", icon: .symbol("info.circle")) { ctx in
            ctx.host.showInfo(url)
            return .dismiss
        }]
        if context.host.isApplicationRunning(at: url) {      // the host is there when the list is built
            list.insert(Action(id: "quit", title: "Quit", icon: .symbol("xmark.circle")) { ctx in
                ctx.host.quitApplication(at: url)
                return .dismiss
            }, at: 0)
        }
        return list
    }
}

/// Instant Send's send hook (section 5).
@MainActor
final class SendToApps: SubjectTargetProvider {
    func sendAction(subject: Item, to context: ActionContext) -> Action? {
        guard context.item.kind == .app, let app = context.item.payload.fileURL,
              let file = subject.payload.fileURL else { return nil }
        return Action(id: "send:app", title: "Open \(subject.title) with \(context.item.title)") { ctx in
            ctx.host.open(file, withApplicationAt: app)
            return .dismiss
        }
    }
}

// --- section 6: the ranker -------------------------------------------------------------------

@MainActor
final class LearnedRanker: Ranker {
    private var picks: [String: [ItemID: Int]] = [:]     // Query.key -> item -> times picked running
    private let storage: StorageRoot
    private let clock: any MonocleClock

    init(storage: StorageRoot, clock: any MonocleClock) {
        self.storage = storage
        self.clock = clock
    }

    func load() { /* read storage.moduleDirectory("Learning") */ }
    func flush() { /* write what is pending */ }

    func recordPick(_ event: PickEvent) {
        picks[Query.key(for: event.query), default: [:]][event.item.id, default: 0] += 1
    }

    func learnedItemIDs(for query: Query) -> [ItemID] {
        Array((picks[Query.key(for: query.raw)] ?? [:]).keys)
    }

    func rerank(query: Query, candidates: inout [Candidate]) {
        guard let learned = picks[Query.key(for: query.raw)] else { return }
        for i in candidates.indices {
            guard let n = learned[candidates[i].item.id] else { continue }
            candidates[i].score += Int32(8 * n)                       // a boost on the real text score
            if n >= 2 { candidates[i].pin = PinLevel.learned }         // an override: row 0
            candidates[i].tieBreak += TieBreak.usageStep               // usage outranks a file's date
        }
    }

    func forget(itemID: ItemID, query: String?) {
        if let query { picks[Query.key(for: query)]?[itemID] = nil } else { for k in picks.keys { picks[k]?[itemID] = nil } }
    }

    func hasMemory(of itemID: ItemID, query: String) -> Bool { picks[Query.key(for: query)]?[itemID] != nil }
}

// --- section 7: a module ---------------------------------------------------------------------

enum NotesModule: MonocleModule {
    static let moduleName = "Notes"

    struct Options: Codable, Equatable {
        var enabled = true
        var folder = "~/Notes"
    }

    static func register(in registrar: ModuleRegistrar) {
        registrar.add(provider: NotesProvider())
        registrar.setKindRank(15, for: "note")                       // after apps, before folders and files
        registrar.add(actions: FileActions(), for: [.file, .folder])
        registrar.add(actions: AppExtras(), for: [.app])

        let ranker = LearnedRanker(storage: registrar.storage, clock: registrar.clock)
        registrar.setRanker(ranker)
        registrar.onStart { ranker.load() }                          // before the first keystroke
        registrar.onStop { ranker.flush() }                          // at quit

        func options() -> Options { registrar.settings.settings.moduleSettings(moduleName, as: Options.self) ?? Options() }
        func change(_ edit: (inout Options) -> Void) {
            var o = options()
            edit(&o)
            registrar.settings.update { $0.setModuleSettings(moduleName, o) }
        }
        registrar.add(settingsPane: SettingsPane(id: moduleName, title: "Notes", symbol: "note.text") {
            [SettingsField(id: "enabled", label: "Show notes in results", kind: .toggle,
                           get: { .bool(options().enabled) }, set: { v in change { $0.enabled = v.boolValue ?? true } }),
             SettingsField(id: "folder", label: "Notes folder", kind: .text(placeholder: "~/Notes"),
                           get: { .string(options().folder) }, set: { v in change { $0.folder = v.stringValue ?? "" } })]
        })
        registrar.add(menuCommand: MenuCommand(title: "Notes", isChecked: { options().enabled }) { change { $0.enabled.toggle() } })
    }
}

// --- the examples do what the document says ----------------------------------------------------

// --- section 15: a provider that declares search scopes ------------------------------------

@MainActor
final class EnginesProvider: Provider {
    let id: ProviderID = "engines"
    let ebay = MonogramTile(colorHex: "#0064D2", monogram: "eB")

    var keywords: [ProviderKeyword] {
        [ProviderKeyword(prefix: "ebay", requiresSpace: true, exclusive: false, title: "Search eBay",
                         scope: ScopeToken(title: "eBay", tile: ebay))]          // placeholder "Search eBay"
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        if query.keyword?.prefix == "ebay" {
            // Typed "ebay lego", or "lego" inside the eBay scope: the same Query either way.
            guard !query.text.isEmpty else { return }
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "ebay:" + query.text), kind: .webSearch,
                                                title: "Search eBay for “\(query.text)”", icon: .tile(ebay)),
                                     score: ScoreScale.prefixMatch(queryLength: query.raw.count)))
            return
        }
        guard !query.text.isEmpty else { return }
        if "ebay".hasPrefix(query.text.lowercased()) {
            // The engine itself: Tab enters its scope, and the row shows "Tab ⇥".
            results.append(Candidate(item: Item(id: ItemID(provider: id, key: "engine:ebay"), kind: "engine", title: "eBay",
                                                subtitle: "Search eBay", icon: .tile(ebay),
                                                scopeEntry: ScopeEntry(provider: id, keyword: "ebay")),
                                     score: ScoreScale.prefixMatch(queryLength: query.text.count)))
        }
        // A fallback row: Tab enters the scope carrying the typed text.
        results.append(Candidate(item: Item(id: ItemID(provider: id, key: "fallback"), kind: .webSearch,
                                            title: "Search eBay for “\(query.text)”", icon: .tile(ebay),
                                            scopeEntry: ScopeEntry(provider: id, keyword: "ebay", text: query.text)),
                                 score: 0, pin: PinLevel.fallback))
    }
}

@MainActor
final class ArchitectureSnippetsTests: XCTestCase {
    func testTheScopeExample() throws {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage), clock: FixedClock(date: Date()))
        registrar.add(provider: EnginesProvider())
        let pipeline = registrar.makePipeline()
        let entered = try XCTUnwrap(pipeline.scopeEntered(byTyping: "ebay lego"))
        XCTAssertEqual(entered.rest, "lego")
        XCTAssertEqual(pipeline.setQuery(entered.rest, scope: entered.scope).map(\.item.title), ["Search eBay for “lego”"])
        let rows = pipeline.setQuery("eb")
        XCTAssertEqual(rows.compactMap(\.item.scopeEntry).compactMap { pipeline.scope(for: $0)?.token.title }, ["eBay", "eBay"])
        // The Keywords table lists it and can rename it.
        let entry = try XCTUnwrap(registrar.keywordCatalog.entry(provider: "engines", keyword: "ebay"))
        XCTAssertTrue(entry.opensScope)
        XCTAssertNil(registrar.keywordCatalog.setPrefix("eb", for: entry))
        XCTAssertEqual(pipeline.scopeEntered(byTyping: "eb lego")?.scope.keyword.prefix, "ebay")
    }

    func testTheSendHookExample() throws {
        let storage = TemporaryStorage.make()
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage))
        registrar.add(actions: AppExtras(), for: [.app])
        registrar.add(subjectTargets: SendToApps())
        let host = RecordingActionHost()
        let file = URL(fileURLWithPath: "/fixture/Report.pdf"), appURL = URL(fileURLWithPath: "/fixture/Viewer.app")
        let subject = Item(id: ItemID(provider: "hold", key: "1"), kind: .file, title: "Report.pdf", payload: .file(file))
        let app = Item(id: ItemID(provider: "apps", key: appURL.path), kind: .app, title: "Viewer", payload: .file(appURL))
        let send = try XCTUnwrap(registrar.actions.sendAction(subject: subject, to: ActionContext(item: app, query: "vi", host: host)))
        XCTAssertEqual(send.perform(ActionContext(item: app, query: "vi", host: host)), .dismiss)
        XCTAssertEqual(host.effects, [.openWith(file, application: appURL)])
        XCTAssertNil(registrar.actions.sendAction(subject: subject, to: ActionContext(item: subject, query: "", host: host)))
        XCTAssertEqual(registrar.actions.actions(for: app, query: "vi", host: host).map(\.id.rawValue), ["showInfo"],
                       "the kind's own actions are untouched")
    }

    func testTheDocumentedExamplesWorkTogether() throws {
        let storage = TemporaryStorage.make("snippets")
        defer { TemporaryStorage.remove(storage) }
        let registrar = ModuleRegistrar(storage: storage, settings: SettingsStore(storage: storage),
                                        clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)))
        registrar.register(modules: [NotesModule.self])
        let providerHost = RecordingProviderHost(storage: storage)
        registrar.startAll(host: providerHost)
        XCTAssertEqual(providerHost.indexChanges, ["notes"])

        let ranker = try XCTUnwrap(registrar.ranker)
        let pipeline = QueryPipeline(providers: registrar.providers, ranker: ranker)
        for (kind, rank) in registrar.kindRanks { pipeline.kindRank[kind] = rank }
        var rows = pipeline.setQuery("e")
        XCTAssertEqual(rows.first?.item.title, "Reading list", "equal scores: the newest note first")
        XCTAssertEqual(rows.map(\.item.title).sorted(), ["Budget 2026", "Meeting notes", "Reading list"])

        // Learning: pick "Meeting notes" for "e" twice and it becomes the top row.
        let meeting = try XCTUnwrap(rows.first { $0.item.title == "Meeting notes" }?.item)
        for _ in 0..<2 { pipeline.recordPick(item: meeting, position: 1, actionID: .open, queryText: "e", date: registrar.clock.now()) }
        rows = pipeline.setQuery("E ")
        XCTAssertEqual(rows.first?.item, meeting)
        XCTAssertEqual(rows.first?.pin, PinLevel.learned)

        // Actions: Return is Open for files and folders; folders can be browsed into; apps get extras, never a new default.
        let host = RecordingActionHost(ranker: ranker)
        let folderURL = URL(fileURLWithPath: NSHomeDirectory() + "/Fixture Folder")
        let folder = Item(id: ItemID(provider: "files", key: folderURL.path), kind: .folder, title: "Fixture Folder", payload: .file(folderURL))
        let list = registrar.actions.actions(for: folder, query: "fix", host: host)
        XCTAssertEqual(list.map(\.id.rawValue), ["open", "openWith", "copyPath", "trash", "browse"])
        XCTAssertEqual(registrar.actions.defaultAction(for: folder, query: "fix", host: host)?.id, .open)
        XCTAssertEqual(list[4].perform(ActionContext(item: folder, query: "fix", host: host)), .setQuery("~/Fixture Folder/"))
        XCTAssertEqual(list[1].perform(ActionContext(item: folder, query: "fix", host: host)), .failed("No application can open Fixture Folder"))
        let appURL = URL(fileURLWithPath: "/fixture/Thing.app")
        let app = Item(id: ItemID(provider: "apps", key: appURL.path), kind: .app, title: "Thing", payload: .file(appURL))
        XCTAssertEqual(registrar.actions.actions(for: app, query: "th", host: host).map(\.id.rawValue), ["showInfo"])
        host.runningApplications = [appURL]
        XCTAssertEqual(registrar.actions.actions(for: app, query: "th", host: host).map(\.id.rawValue), ["quit", "showInfo"])

        // Settings: the pane and the menu switch edit the same value, stored under "modules".
        let pane = try XCTUnwrap(registrar.settingsPanes.first)
        XCTAssertEqual(pane.fields().map(\.id), ["enabled", "folder"])
        XCTAssertEqual(registrar.menuCommands[0].isChecked?(), true)
        pane.fields()[0].set(.bool(false))
        XCTAssertEqual(registrar.menuCommands[0].isChecked?(), false)
        registrar.menuCommands[0].run()
        XCTAssertEqual(pane.fields()[0].get(), .bool(true))
        pane.fields()[1].set(.string("~/Documents/Notes"))
        XCTAssertEqual(SettingsStore(storage: storage).settings.moduleSettings("Notes", as: NotesModule.Options.self),
                       NotesModule.Options(enabled: true, folder: "~/Documents/Notes"))
        registrar.stopAll()
    }
}
