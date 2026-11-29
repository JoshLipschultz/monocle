import Foundation
import LearningKit
import MonocleCore

/// `registrar.clock` as the kit's clock.
struct KitClock: LearningClock {
    let clock: any MonocleClock
    func now() -> Date { clock.now() }
}

/// One learned association as the settings page lists it.
struct LearnedPickRow: Equatable {
    /// The typed text, normalised ("ch").
    var query: String
    /// The kit's string for the item (see `StoredID`).
    var storedID: String
    /// nil when the stored string was not written by this module.
    var itemID: ItemID?
    var count: Int
    var lastUsed: Date
    /// The item is the first result for `query` whatever its text score.
    var isOverride: Bool
}

/// Monocle's ranker: what the user picked for a typed text ranks higher the next time
/// (SPEC 13). A thin adapter from `MonocleCore.Ranker` to `LearningKit.LearningStore`.
///
/// What a candidate gets, from the kit's per-candidate numbers only (never from the order the kit
/// would put rows in, because `rerank` is also handed subsets of the rows):
/// - `score += learnedBoost`: 1.5 units after one pick, growing towards 3, half per character for
///   a neighbouring text ("c" and "chr" for a pick made under "ch"). One unit is 8 points, see
///   `LearnedRanker.tuning`.
/// - `pin = PinLevel.learned` for the item picked twice running for exactly this text. Another
///   item takes that over only by being picked twice running itself.
/// - `tieBreak += n * TieBreak.usageStep`, n in 1...32767, from the item's use over time (30-day
///   half-life). It only orders rows whose scores and kinds are equal; it is never added to the score.
///
/// Cost on the keystroke: one byte-wise dictionary lookup per candidate; candidates the store
/// has never seen stop there. The ones it knows go to the kit's `adjust` through a buffer that is
/// reused between keystrokes, in runs of at most 64 so the kit stays on its allocation-free sort.
/// The kit's strings are made once per item (when it is first picked, or at load), not per keystroke.
@MainActor
final class LearnedRanker: Ranker {
    /// The kit's constants as Monocle uses them. `scoreUnit` is 8: one more consecutive character
    /// in the engine's scale (`ScoringConfig.apps.consecutive`), and twice the gap between a match
    /// at the start of a name and one at the start of a later word. So a single pick (+12) lifts
    /// "Google Chrome" over "Chess" for "ch" (60 against 64) but not over a clearly better match.
    static var tuning: LearningTuning {
        var t = LearningTuning()
        t.scoreUnit = Double(ScoringConfig.apps.consecutive)
        return t
    }

    /// Rows of these kinds are answers or passing content, not things to come back to:
    /// a calculation, an inline answer, a row of the action list, a clipboard entry.
    static let unlearnableKinds: Set<MonocleCore.ItemKind> = [.calculation, .text, .action, .clipboard]

    /// Rows that stand for whatever was typed: the fallback web searches ("Search Google for
    /// “cats”") and the assistants' Ask rows. Their id is the same for every text, so a pick
    /// teaches nothing about the text, and keeping it would only put a history of searches and
    /// questions on disk and on the Learning page. Only their use is counted (as for a bare
    /// keyword). A search asked for by keyword ("w cats") is learned as usual.
    static func learnsUsageOnly(_ item: Item) -> Bool {
        if item.kind == MonocleCore.ItemKind("ai.prompt") { return true }
        return item.kind == .webSearch && item.id.key.hasPrefix("fallback:")
    }

    /// Kinds whose rows take a weaker boost from a pick made under a NEIGHBOURING text ("c" for
    /// a pick under "ch") into their score. Opening an application, a file or a folder is what the
    /// user came for and costs nothing if it is the wrong one. Every other kind (a command, a
    /// settings pane, a web search) keeps such a boost out of its score: on a one-letter text
    /// every name-start match ties at the same score, so any neighbour boost decided row 0, and
    /// "s" and Return slept the Mac after Sleep had been picked under "sl". Those rows still get
    /// their usage in `tieBreak`, and everything learned for exactly the text typed.
    /// A developer project is a folder too (and learns from its folder row's picks).
    static let neighbourBoostedKinds: Set<MonocleCore.ItemKind> = [.app, .file, .folder, .project]

    /// How many remembered items the pipeline is asked to bring back per keystroke: each costs a
    /// call to its provider. The override comes first, then the strongest boosts.
    static let maxLearnedIDs = 24

    private struct ExactPick {
        var count: Int32
        var isOverride: Bool
    }

    private let storage: StorageRoot
    private let clock: any MonocleClock
    private let scheduler: any LearningScheduler
    private let tuning: LearningTuning
    /// The exclusive keywords in force, for the two calls that get a text and not a `Query`.
    private let keywords: @MainActor () -> [ProviderKeyword]
    /// What may be kept of a pick (`PickRetention`, from the module that owns the row): a web
    /// search on an engine whose Remember searches is off keeps its use but not its terms.
    private let retention: @MainActor (Item) -> PickRetentionKept

    /// nil until `load()`; every method is a no-op until then.
    private(set) var store: LearningStore?
    /// The master switch. Off: nothing is recorded and nothing is applied; what was learned is kept.
    var isEnabled = true
    /// Called after anything the settings page shows changed.
    var onChange: (@MainActor () -> Void)?
    /// Kept so the observation lives as long as the ranker.
    var settingsObservation: SettingsStore.Observation?

    /// Every item the store knows, by the item's id. Only these are handed to the kit.
    private var known: [ItemRef: String] = [:]
    private var itemIDs: [String: ItemID] = [:]
    /// The used items, most recent first (`recentItemIDs`), sorted once per change of the store
    /// (`resync`) rather than per ask: the launcher remakes the recent items on every index
    /// change, which can land on a show.
    private var recentOrder: [ItemID] = []
    /// The picks made under exactly one text: normalised text -> stored id. A mirror of the store,
    /// rebuilt after every change (never on a keystroke). Used where memory from neighbouring
    /// texts must not apply, and to answer "is anything learned at all" without asking the kit.
    private var exact: [String: [String: ExactPick]] = [:]
    /// Titles seen in this session, for the settings page when a provider cannot name an item.
    private var titles: [String: String] = [:]
    private var scratch: [LearningKit.Candidate] = []

    init(storage: StorageRoot, clock: any MonocleClock, scheduler: any LearningScheduler = DispatchScheduler(),
         tuning: LearningTuning = LearnedRanker.tuning,
         keywords: @escaping @MainActor () -> [ProviderKeyword] = { [] },
         retention: @escaping @MainActor (Item) -> PickRetentionKept = { _ in .textAndItem }) {
        self.storage = storage
        self.retention = retention
        self.clock = clock
        self.scheduler = scheduler
        self.tuning = tuning
        self.keywords = keywords
        scratch.reserveCapacity(64)
    }

    // MARK: Lifecycle

    /// Reads the store (`registrar.onStart`: before the first keystroke). Nothing is created on
    /// disk until there is something to save.
    func load() {
        let directory = storage.moduleDirectory(LearningModule.moduleName)
        let store = LearningStore(storage: DirectoryStorage(directory: directory), clock: KitClock(clock: clock),
                                  scheduler: scheduler, tuning: tuning)
        switch store.loadStatus {
        case .noFile, .loaded: break
        case .repaired(let dropped): Log.line("learning: \(dropped) damaged entries were dropped")
        case .corruptMovedAside: Log.line("learning: the store could not be read and was moved aside; starting empty")
        case .newerVersionMovedAside(let v): Log.line("learning: the store is from a newer version (\(v)) and was moved aside; starting empty")
        case .unreadable: Log.line("learning: the store could not be read; nothing learned in this session will be saved")
        }
        self.store = store
        resync()
    }

    /// Writes what is pending (`registrar.onStop`).
    func flush() {
        guard let store else { return }
        do { try store.flush() } catch { Log.line("learning: could not save: \(error.localizedDescription)") }
    }

    /// Rebuilds the mirrors from the store. Runs after a pick, a forget or a reset.
    private func resync() {
        exact.removeAll(keepingCapacity: true)
        known.removeAll(keepingCapacity: true)
        itemIDs.removeAll(keepingCapacity: true)
        recentOrder.removeAll(keepingCapacity: true)
        guard let store else { return }
        let usage = store.usage()
        for u in usage {
            guard let id = StoredID.decode(u.itemID) else { continue }
            known[ItemRef(id)] = u.itemID
            itemIDs[u.itemID] = id
        }
        // Usage forgotten (`forgetUse`) while a pick keeps the item: not used, not recent.
        recentOrder = usage.filter { $0.score > 0 }.sorted {
            if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
            return $0.itemID < $1.itemID
        }.compactMap { itemIDs[$0.itemID] }
        for p in store.learnedPicks() {
            exact[p.query, default: [:]][p.itemID] = ExactPick(count: Int32(clamping: p.count), isOverride: p.isOverride)
        }
    }

    private func changed() {
        resync()
        onChange?()
    }

    // MARK: Projects learn from their folder

    /// A developer project's row ("projects:<path>", MonocleProjects) is the same folder file
    /// search listed as "files:<path>" before the project row took its place: what was learned
    /// for the folder row counts for the project row until the project has memory of its own
    /// (its first pick is recorded under its own id, so recent items show the project). Asked
    /// only on a miss, so a row the store does know, or any other provider's, pays one string
    /// comparison at most.
    static let projectsProvider = "projects"
    static let filesProvider = "files"

    @inline(__always)
    private func storedID(provider: String, key: String) -> String? {
        if let stored = known[ItemRef(provider: provider, key: key)] { return stored }
        guard provider == LearnedRanker.projectsProvider else { return nil }
        return known[ItemRef(provider: LearnedRanker.filesProvider, key: key)]
    }

    private func storedID(_ id: ItemID) -> String? { storedID(provider: id.provider.rawValue, key: id.key) }

    /// Every stored id that lists `id` among the recent items: its own, and for a project row
    /// also its folder row's, which the recent items show as the project (FilesProvider's
    /// `recentItem(for:)`). "Remove from Recents" forgets the use of each.
    private func usageIDs(_ id: ItemID) -> [String] {
        var out: [String] = []
        if let own = known[ItemRef(provider: id.provider.rawValue, key: id.key)] { out.append(own) }
        if id.provider.rawValue == LearnedRanker.projectsProvider,
           let folder = known[ItemRef(provider: LearnedRanker.filesProvider, key: id.key)] { out.append(folder) }
        return out
    }

    /// The folder row an id's project row stands for in the recent items, if `id` is a project's.
    private static func folderID(of id: ItemID) -> ItemID? {
        id.provider.rawValue == projectsProvider ? ItemID(provider: ProviderID(filesProvider), key: id.key) : nil
    }

    // MARK: Keywords

    /// Whether memory from neighbouring texts could come from outside the active exclusive
    /// keyword. With `distance` or fewer characters after the keyword, a neighbour that many
    /// characters shorter is the keyword alone or less ("w" for "w c", "~" for "~/a"): a text
    /// typed WITHOUT the keyword. Then only what was learned for exactly this text applies.
    private func exactOnly(keyword: ProviderKeyword?, text: String) -> Bool {
        guard keyword != nil else { return false }
        var n = 0
        for ch in text where !ch.isWhitespace {
            n += 1
            if n > tuning.maxNeighbourDistance { return false }
        }
        return true
    }

    /// The same decision for a bare text (`hasMemory`, `forget`): finds the exclusive keyword the
    /// way the router does, longest prefix first.
    private func exactOnly(raw: String) -> Bool {
        let active = keywords().filter { $0.exclusive && !$0.prefix.isEmpty }.sorted { $0.prefix.count > $1.prefix.count }
        for k in active {
            if let rest = QueryRouter.strip(k, from: raw) { return exactOnly(keyword: k, text: rest) }
        }
        return false
    }

    /// A keyword with nothing after it ("emoji ", "quit ", "w "), exclusive or not. Its normalised
    /// form is the keyword itself, the same key a plain text would have ("quit"), so nothing is
    /// learned for it or applied to it: only usage counts. (Otherwise Safari picked twice under
    /// "quit " would be pinned to row 0 of "quit " and of the plain word, whichever app is in front.)
    /// Whether what was typed plausibly names the item, so a pick under it is worth learning.
    /// A pick is learned for its text only when the text, with any keyword in front taken off,
    /// is a fuzzy match on the item's name (`fuzzyNames`). A path typed to browse ("~/Desktop/")
    /// never is: it finds a folder's contents, not this one row. Otherwise only the use counts,
    /// so the recent items still show it. Not on the keystroke path: once per pick.
    func textNames(_ raw: String, _ item: Item) -> Bool {
        if raw == FileFiling.destinationQuery { return true }   // Move to…'s own key, not typed text
        let trimmed = raw.drop { $0.isWhitespace }
        if trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") || trimmed == "~" { return false }
        if LearnedRanker.fuzzyNames(String(trimmed), item.title) { return true }
        for k in keywords() where !k.prefix.isEmpty {
            if let rest = QueryRouter.strip(k, from: raw), LearnedRanker.fuzzyNames(rest, item.title) { return true }
        }
        return false
    }

    /// The typed letters and digits, together anywhere in `title` ("no" Keynote), or in order with
    /// gaps, the first of them at the start of a word: "ch" Chess, "gc" Google Chrome, "chrm" Chrome, "dscf" DSCF0001.JPG, "annual report"
    /// Annual Report 2024.pdf. Case, accents, spaces and punctuation do not count. A word starts
    /// at the beginning, after a space or punctuation, at a capital after a small letter
    /// ("ChatGPT"), and where letters turn to digits or back ("DSCF0001").
    static func fuzzyNames(_ text: String, _ title: String) -> Bool {
        let fold: (String) -> [Character] = {
            Array($0.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
        }
        let typed = fold(text).filter { $0.isLetter || $0.isNumber }
        guard !typed.isEmpty else { return false }
        let original = Array(title)
        let name = fold(title)
        guard name.count == original.count else { return fold(title).filter { $0.isLetter || $0.isNumber }.starts(with: typed) }
        var starts: [Int] = []
        var letters: [Int] = []   // indexes of the letters and digits, in order
        for i in name.indices where name[i].isLetter || name[i].isNumber {
            let prev: Character? = i > 0 ? original[i - 1] : nil
            let isStart: Bool = {
                guard let prev else { return true }
                if !(prev.isLetter || prev.isNumber) { return true }
                if prev.isLowercase && original[i].isUppercase { return true }
                return prev.isNumber != original[i].isNumber
            }()
            if isStart { starts.append(letters.count) }
            letters.append(i)
        }
        let compact = letters.map { name[$0] }
        if compact.count >= typed.count {
            for s in 0...(compact.count - typed.count) where compact[s] == typed[0] {
                if Array(compact[s..<(s + typed.count)]) == typed { return true }
            }
        }
        for s in starts where name[letters[s]] == typed[0] {
            var k = 1
            var j = s + 1
            while k < typed.count, j < letters.count {
                if name[letters[j]] == typed[k] { k += 1 }
                j += 1
            }
            if k == typed.count { return true }
        }
        return false
    }

    func isBareKeyword(_ raw: String) -> Bool {
        // Cheap test first: a bare keyword ends in its space, or is a short sign ("=", ":", "~/").
        guard let last = raw.last, last.isWhitespace || raw.count <= 2 else { return false }
        for k in keywords() where !k.prefix.isEmpty {
            if let rest = QueryRouter.strip(k, from: raw), !rest.contains(where: { !$0.isWhitespace }) { return true }
        }
        return false
    }

    // MARK: Ranker

    func learnedItemIDs(for query: Query) -> [ItemID] {
        guard isEnabled, let store, !exact.isEmpty, !isBareKeyword(query.raw) else { return [] }
        var out: [ItemID] = []
        if exactOnly(keyword: query.keyword, text: query.text) {
            guard !query.text.isEmpty, let picks = exact[QueryNormalizer.normalize(query.raw)] else { return [] }
            let ordered = picks.sorted {
                if $0.value.isOverride != $1.value.isOverride { return $0.value.isOverride }
                if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
                return $0.key < $1.key
            }
            for (stored, _) in ordered.prefix(LearnedRanker.maxLearnedIDs) {
                if let id = itemIDs[stored] { out.append(id) }
            }
            return out
        }
        let learned = store.learnedItems(for: query.raw)
        guard !learned.boostedIDs.isEmpty else { return [] }
        out.reserveCapacity(min(learned.boostedIDs.count, LearnedRanker.maxLearnedIDs))
        if let first = learned.overrideID, let id = itemIDs[first] { out.append(id) }
        for stored in learned.boostedIDs where stored != learned.overrideID {
            if out.count >= LearnedRanker.maxLearnedIDs { break }
            if let id = itemIDs[stored] { out.append(id) }
        }
        return out
    }

    func rerank(query: Query, candidates: inout [MonocleCore.Candidate]) {
        guard isEnabled, let store, !known.isEmpty else { return }
        // A bare keyword: usage only (exact mode with nothing learned for it).
        let bare = isBareKeyword(query.raw)
        let exactMode = bare || exactOnly(keyword: query.keyword, text: query.text)
        // What was picked under exactly this text: in exact mode the only memory that applies,
        // otherwise what tells a boost of its own from one carried over from a neighbour.
        let exactPicks = query.text.isEmpty || bare ? nil : exact[QueryNormalizer.normalize(query.raw)]

        scratch.removeAll(keepingCapacity: true)
        for i in candidates.indices {
            guard let stored = storedID(provider: candidates[i].item.id.provider.rawValue, key: candidates[i].item.id.key)
            else { continue }
            // The kit sorts what it is given; the row's place in `candidates` travels in the text
            // score (descending, so the kit finds the run already in order).
            scratch.append(LearningKit.Candidate(id: stored, textScore: -Double(i)))
            if scratch.count == 64 { apply(store, query.raw, exactMode, exactPicks, &candidates) }
        }
        if !scratch.isEmpty { apply(store, query.raw, exactMode, exactPicks, &candidates) }
    }

    /// Runs the kit over `scratch` and writes each row's own numbers back to its candidate.
    private func apply(_ store: LearningStore, _ raw: String, _ exactMode: Bool, _ exactPicks: [String: ExactPick]?,
                       _ candidates: inout [MonocleCore.Candidate]) {
        store.adjust(query: raw, candidates: &scratch)
        let usageCap = min(max(tuning.frecencyBonusMax, 0), 0.999) * tuning.scoreUnit
        for row in scratch {
            let i = Int(-row.textScore)
            var boost = row.learnedBoost
            var isOverride = row.isOverride
            if exactMode {
                let pick = exactPicks?[row.id]
                boost = pick.map { tuning.pickBoostMax * tuning.scoreUnit * (1 - exp2(-Double($0.count))) } ?? 0
                isOverride = pick?.isOverride ?? false
            } else if boost > 0, exactPicks?[row.id] == nil,
                      !LearnedRanker.neighbourBoostedKinds.contains(candidates[i].item.kind) {
                boost = 0                                    // only a neighbour's: see `neighbourBoostedKinds`
            }
            if boost > 0 {
                let points = max(1, Int64(boost.rounded()))
                candidates[i].score = Int32(clamping: Int64(candidates[i].score) + points)
            }
            if isOverride, candidates[i].pin < PinLevel.learned { candidates[i].pin = PinLevel.learned }
            if row.usageBonus > 0, usageCap > 0 {
                let fraction = min(row.usageBonus / usageCap, 1)
                let wanted = max(1, Int64((fraction * Double(TieBreak.maxUsageSteps)).rounded()))
                // Whole steps only, and never past Int32: the provider's low 16 bits stay as they are.
                let current = Int64(candidates[i].tieBreak)
                let room = (Int64(Int32.max) - current) / Int64(TieBreak.usageStep)
                let steps = min(wanted, Int64(TieBreak.maxUsageSteps), max(0, room))
                candidates[i].tieBreak = Int32(current + steps * Int64(TieBreak.usageStep))
            }
        }
        scratch.removeAll(keepingCapacity: true)
    }

    func recordPick(_ event: PickEvent) {
        guard isEnabled, let store, !LearnedRanker.unlearnableKinds.contains(event.item.kind) else { return }
        let stored = known[ItemRef(event.item.id)] ?? StoredID.encode(event.item.id)
        guard stored.utf8.count <= tuning.maxItemIDBytes else { return }
        let kept = retention(event.item)
        guard kept != .nothing else { return }
        let usageOnly = kept == .usageOnly || event.fromRecents || isBareKeyword(event.query) || LearnedRanker.learnsUsageOnly(event.item)
            || !textNames(event.query, event.item)
        store.recordPick(query: usageOnly ? "" : event.query, itemID: stored)
        // A title made of private text is not kept either (it would name the row on the Learning page).
        if kept == .textAndItem { titles[stored] = event.item.title }
        changed()
    }

    /// Forgets what makes `itemID` rank higher for `query`: the pick made under exactly that
    /// text and the picks under neighbouring texts that carry a weaker boost to it, so the row is
    /// back where its text score puts it and `hasMemory` is false afterwards. nil: the item is
    /// forgotten everywhere, with its usage.
    func forget(itemID: ItemID, query: String?) {
        guard let store, let stored = storedID(itemID) else { return }
        guard let query else {
            store.forget(itemID: stored)
            changed()
            return
        }
        let key = QueryNormalizer.normalize(query)
        guard !key.isEmpty, !isBareKeyword(query) else { return }
        var removed = store.forget(query: key, itemID: stored)
        if !exactOnly(raw: query) {
            for (other, picks) in exact where other != key && picks[stored] != nil {
                if LearnedRanker.areNeighbours(other, key, distance: tuning.maxNeighbourDistance),
                   store.forget(query: other, itemID: stored) { removed = true }
            }
        }
        if removed { changed() }
    }

    /// Forgets only that `itemID` was used ("Remove from Recents"): it leaves the recent items,
    /// and the picks made for what was typed stay, so "saf" still finds Safari.
    func forgetUse(of itemID: ItemID) {
        guard let store else { return }
        let stored = usageIDs(itemID)
        guard !stored.isEmpty else { return }
        for id in stored { store.forgetUsage(itemID: id) }
        changed()
    }

    /// Whether `itemID` is among the `limit` most recently used: itself, or for a project row
    /// the folder row the recent items show as it. For "Remove from Recents" in the Tab list.
    func isRecent(_ itemID: ItemID, limit: Int = LearnedRanker.recentIDsChecked) -> Bool {
        let ids = recentItemIDs(limit: limit)
        if ids.contains(itemID) { return true }
        guard let folder = LearnedRanker.folderID(of: itemID) else { return false }
        return ids.contains(folder)
    }

    /// `hasMemory` for a row whose kind is known: a kind that takes no boost from neighbouring
    /// texts (`neighbourBoostedKinds`) has memory only of what was picked for exactly this text,
    /// so Forget is not offered on a row that nothing lifts.
    func hasMemory(of item: Item, query: String) -> Bool {
        guard hasMemory(of: item.id, query: query) else { return false }
        if LearnedRanker.neighbourBoostedKinds.contains(item.kind) { return true }
        guard let stored = storedID(item.id) else { return false }
        return exact[QueryNormalizer.normalize(query)]?[stored] != nil
    }

    func hasMemory(of itemID: ItemID, query: String) -> Bool {
        guard isEnabled, let store, !exact.isEmpty, let stored = storedID(itemID) else { return false }
        let key = QueryNormalizer.normalize(query)
        guard !key.isEmpty, !isBareKeyword(query) else { return false }
        if exact[key]?[stored] != nil { return true }
        if exactOnly(raw: query) { return false }
        return store.learnedItems(for: query).boostedIDs.contains(stored)
    }

    /// One text is the other with up to `distance` more characters at the end.
    static func areNeighbours(_ a: String, _ b: String, distance: Int) -> Bool {
        let x = a.unicodeScalars, y = b.unicodeScalars
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        return long.count - short.count <= distance && long.starts(with: short)
    }

    /// The items used most recently, newest first (the recent items on the empty field, SPEC
    /// 24), from the use the store already keeps. Nothing while learning is switched off: what
    /// was learned is then not applied anywhere. From the order kept since the store last
    /// changed: no sort on the ask.
    /// How many recent ids "Remove from Recents" looks through: more than the panel lists, as
    /// some are skipped there (gone, or the same engine twice).
    static let recentIDsChecked = 24

    func recentItemIDs(limit: Int) -> [ItemID] {
        guard isEnabled, store != nil, limit > 0 else { return [] }
        return Array(recentOrder.prefix(limit))
    }

    // MARK: For the settings page

    /// Every learned association, most recently used first.
    func learnedPicks() -> [LearnedPickRow] {
        guard let store else { return [] }
        return store.learnedPicks()
            .map { LearnedPickRow(query: $0.query, storedID: $0.itemID, itemID: itemIDs[$0.itemID] ?? StoredID.decode($0.itemID),
                                  count: $0.count, lastUsed: $0.lastUsed, isOverride: $0.isOverride) }
            .sorted {
                if $0.lastUsed != $1.lastUsed { return $0.lastUsed > $1.lastUsed }
                if $0.query != $1.query { return $0.query < $1.query }
                return $0.storedID < $1.storedID
            }
    }

    /// Whether the store holds anything at all (picks, or usage alone).
    var hasAnything: Bool { !known.isEmpty || !exact.isEmpty }

    /// Forgets one row of the settings page: that item for exactly that text.
    func forget(row: LearnedPickRow) {
        guard let store, store.forget(query: row.query, itemID: row.storedID) else { return }
        changed()
    }

    /// Forgets everything: picks, usage, and copies of unreadable stores that were moved aside.
    func resetAll() {
        guard let store else { return }
        if let error = store.resetAll() { Log.line("learning: could not remove old copies: \(error.localizedDescription)") }
        titles.removeAll()
        changed()
    }

    /// A title seen for the item in this session, if any.
    func rememberedTitle(for storedID: String) -> String? { titles[storedID] }
}
