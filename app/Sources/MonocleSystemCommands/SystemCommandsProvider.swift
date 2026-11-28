import Foundation
import MonocleCore
import SystemCommandsKit

public extension ItemKind {
    /// A system command row (Lock Screen, Restart, ...). Minted by MonocleSystemCommands.
    static let systemCommand: ItemKind = "systemCommand"
}

/// System commands as result rows.
///
/// **Matching.** Whether a command matches is the kit's decision (`SystemCommandCatalogue.search`:
/// the text is the whole of, the start of, or the start of a word of the title or an alias).
/// It is deliberately stricter than the engine's subsequence matching, so Restart or Empty
/// Trash never turn up for scattered letters. The score is then MonocleCore's: the matched
/// phrase is scored by a `MatchEngine` with the apps tuning, so a command and an application
/// matched the same way get the same number and the kind rank (apps first) decides.
///
/// A command found only through one of its other names ("power" for Shut Down, "light" for
/// Turn Dark Mode On or Off) does not show what was typed, so it scores one point under what
/// the engine gives the same text at the start of a later word of a title
/// (`ScoreScale.wordStartMatch`). An application or a pane that shows the typed word anywhere
/// a word starts ("Adobe Lightroom", "Microsoft PowerPoint") is therefore always above it, and
/// so is every row whose title starts with the text. If the command's own title matches at
/// least as well ("lock" is another name of Lock Screen and the start of its title), the title's
/// score is used.
///
/// **Cost per keystroke.** One kit search over 16 commands (two small arrays) and one
/// single-slot engine score per hit. No I/O. Whether a command is available now (a disk to
/// eject) is asked off the main actor each time the launcher is shown (`launcherDidShow`),
/// never from a keystroke.
@MainActor
final class SystemCommandsProvider: Provider {
    let id: ProviderID = SystemCommandsModule.providerID
    /// How old the availability snapshot may be before showing the launcher asks for a new
    /// one (so opening and closing the panel in quick succession asks once).
    static let availabilityMaxAge: TimeInterval = 3

    private let service: SystemCommandsService
    private var clock: any MonocleClock
    private weak var host: (any ProviderHost)?

    private var visible = SystemCommandCatalogue(commands: [])
    private var items: [SystemCommandID: Item] = [:]
    /// Catalogue position and the engine slot of the command's first phrase (its title).
    private var places: [SystemCommandID: (index: Int, firstSlot: Int)] = [:]
    private var engine = MatchEngine(config: .apps)
    private var lastAvailabilityRequest: Date?
    /// The last background availability check, for tests to wait on.
    private(set) var availabilityTask: Task<Void, Never>?

    init(service: SystemCommandsService, clock: any MonocleClock) {
        self.service = service
        self.clock = clock
        service.observe { [weak self] in self?.rebuild() }
    }

    var status: ProviderStatus {
        ProviderStatus(itemCount: visible.commands.count, message: service.lastFailure ?? service.settingsProblem)
    }

    func start(host: any ProviderHost) {
        self.host = host
        clock = host.clock
        if !service.isLoaded { service.load() }
        rebuild(report: false)      // the first fill happens before any query: nothing to refresh
        host.prewarmIcons(visible.commands.map { .symbol(SystemCommandText.symbolName(for: $0)) })
        requestAvailability()
    }

    /// Rescan Now: read the settings file again (a hand edit) and ask the machine again.
    func reindex() {
        service.load()
        rebuild()
        requestAvailability()
    }

    private func requestAvailability() {
        lastAvailabilityRequest = clock.now()
        availabilityTask = service.refreshAvailabilityInBackground()
    }

    /// The launcher was just shown: look again at what the commands depend on.
    func launcherDidShow() { refreshIfStale() }

    /// Starts a new availability check when the snapshot is older than `availabilityMaxAge`.
    /// The check itself runs off the main actor and ends in `indexDidChange` only if the
    /// answer changed.
    private func refreshIfStale() {
        let now = clock.now()
        if let last = lastAvailabilityRequest, now.timeIntervalSince(last) < Self.availabilityMaxAge { return }
        requestAvailability()
    }

    /// Rebuilds the in-memory index from the service (16 commands: microseconds) and
    /// reports a change of the visible set once.
    private func rebuild(report: Bool = true) {
        let next = service.visibleCatalogue
        let changed = next.commands.map(\.id) != visible.commands.map(\.id)
        guard changed || items.isEmpty else { return }
        visible = next
        items.removeAll(keepingCapacity: true)
        places.removeAll(keepingCapacity: true)
        var names: [String] = []
        for (index, command) in next.commands.enumerated() {
            places[command.id] = (index, names.count)
            names.append(contentsOf: command.searchTerms)
            items[command.id] = Self.makeItem(command, provider: id)
        }
        engine.build(names: names, priorities: [])
        if changed && report { host?.indexDidChange(id) }
    }

    static func makeItem(_ command: SystemCommand, provider: ProviderID) -> Item {
        Item(id: ItemID(provider: provider, key: command.id.rawValue), kind: .systemCommand, title: command.title,
             subtitle: SystemCommandText.detail(for: command), icon: .symbol(SystemCommandText.symbolName(for: command)))
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        guard !query.text.isEmpty else { return }
        for match in visible.search(query.text) {
            if let c = candidate(for: match, text: query.text) { results.append(c) }
        }
    }

    private func candidate(for match: SystemCommandMatch, text: String) -> Candidate? {
        let command = match.command
        guard let item = items[command.id], let place = places[command.id] else { return nil }
        var score: Int32?
        if let term = command.searchTerms.firstIndex(of: match.matchedTerm) {
            score = engine.score(text, slot: place.firstSlot + term)
        }
        // The kit folds case, width, diacritics and hyphens; the engine does not. For those
        // few texts ("shut-down") place the row on the engine's scale by the kit's tier.
        let length = text.utf8.count
        let fallback = match.tier == .wordPrefix ? ScoreScale.weakMatch(queryLength: length)
            : ScoreScale.prefixMatch(queryLength: length)
        // Among commands with the same score: one found by its title before one found by an
        // alias, then catalogue order (the kit's own order).
        let order = UInt16(clamping: (match.matchedAlias ? 0 : 1_000) + max(0, 999 - place.index))
        var points = score ?? fallback
        if match.matchedAlias {
            // Found by another name: strictly under a title that shows the text where a word
            // starts (see the type's comment), unless this command's own title matches better.
            let ceiling = ScoreScale.wordStartMatch(queryLength: length) - 1
            points = max(min(points, ceiling), engine.score(text, slot: place.firstSlot) ?? Int32.min)
        }
        return Candidate(item: item, score: points, tieBreak: TieBreak.value(provider: order))
    }

    func item(for id: ItemID) -> Item? {
        guard id.provider == self.id else { return nil }
        return items[SystemCommandID(rawValue: id.key)]
    }

    // `candidate(for:query:)`: the protocol's default (run `query`, look the id up) is right
    // here, because this provider never cuts its results.
}
