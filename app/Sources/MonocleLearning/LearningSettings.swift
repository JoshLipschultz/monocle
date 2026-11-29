import Foundation
import MonocleCore

/// Settings > Learning: the master switch, what was learned (typed text → item, how often, when
/// last), Forget per row and Forget Everything.
///
/// The settings window draws a page from plain fields and has no read-only list, so each
/// learned pick is one row with a Forget button. Forget Everything… is a button that asks first: the
/// window shows `resetQuestion` as an alert and calls `set` only on Forget Everything.
@MainActor
final class LearningSettingsPage {
    /// How many picks are listed; the rest are counted in one line. The newest come first.
    static let maxListed = 20
    static let resetTitle = "Forget Everything…"
    /// What Forget Everything asks. What was learned cannot be got back, so the alert is critical.
    static let resetQuestion = SettingsConfirmation(
        message: "Forget everything Monocle has learned?",
        detail: "Every learned pick, and how often each item was used, will be forgotten. Abbreviations you assigned are kept. You can’t undo this.",
        button: "Forget Everything", losesData: true)

    private let ranker: LearnedRanker
    private let settings: SettingsStore
    private let clock: any MonocleClock
    /// The row an item would be for a typed text (normalised, as stored), from its provider.
    private let item: @MainActor (ItemID, String) -> Item?
    var calendar = Calendar.current
    var locale = Locale.current

    init(ranker: LearnedRanker, settings: SettingsStore, clock: any MonocleClock,
         item: @escaping @MainActor (ItemID, String) -> Item?) {
        self.ranker = ranker
        self.settings = settings
        self.clock = clock
        self.item = item
    }

    // MARK: The switch

    static func isEnabled(in settings: Settings) -> Bool {
        settings.modules[LearningModule.moduleName]?["enabled"]?.boolValue ?? true
    }

    func setEnabled(_ on: Bool) {
        settings.update { s in
            var object = s.modules[LearningModule.moduleName]?.objectValue ?? [:]
            object["enabled"] = .bool(on)
            s.modules[LearningModule.moduleName] = .object(object)
        }
        // The ranker hears it through its observation; set it here too so the page is right at once.
        ranker.isEnabled = on
    }

    // MARK: Wording

    /// What the row is called: the provider's title for the item under the learned text (a web
    /// search's title carries the text, "Search Wikipedia for “cats”", whatever was typed last),
    /// else the one seen when it was picked, else the last part of its key (a path's file name
    /// without ".app").
    func title(for row: LearnedPickRow) -> String {
        if let id = row.itemID {
            if let current = item(id, row.query)?.title, !current.isEmpty { return current }
            if let seen = ranker.rememberedTitle(for: row.storedID) { return seen }
            let key = id.key
            guard key.contains("/") else { return key }
            let name = (key as NSString).lastPathComponent
            return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
        }
        return ranker.rememberedTitle(for: row.storedID) ?? "Unknown item"
    }

    func lastUsedText(_ date: Date) -> String {
        let now = clock.now()
        if calendar.isDate(date, inSameDayAs: now) { return "most recently today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "most recently yesterday"
        }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.dateStyle = .medium
        f.timeStyle = .none
        return "most recently on \(f.string(from: date))"
    }

    func detail(for row: LearnedPickRow) -> String {
        let times = row.count == 1 ? "Picked once" : "Picked \(row.count) times"
        let first = row.isOverride ? " Always the first result for “\(row.query)”." : ""
        return "\(times), \(lastUsedText(row.lastUsed)).\(first)"
    }

    // MARK: Fields

    func fields() -> [SettingsField] {
        var fields = [
            SettingsField(id: "enabled", label: "Learn from what you pick",
                          help: "A result you pick for a typed text ranks higher for that text; picked twice in a row, it comes first. Turning this off keeps what was learned without using it.",
                          kind: .toggle,
                          get: { [weak self] in .bool(self?.ranker.isEnabled ?? true) },
                          set: { [weak self] value in self?.setEnabled(value.boolValue ?? true) }),
        ]
        let picks = ranker.learnedPicks()
        if picks.isEmpty {
            fields.append(SettingsField(id: "none", label: "Learned picks", kind: .info,
                                        get: { .string("Nothing yet. Type a few letters, pick the result you meant, and it is listed here.") }))
        }
        for row in picks.prefix(LearningSettingsPage.maxListed) {
            fields.append(SettingsField(id: "forget:\(row.query)\u{1F}\(row.storedID)",
                                        label: "\(row.query) → \(title(for: row))",
                                        help: detail(for: row),
                                        kind: .button(title: "Forget"),
                                        get: { .null },
                                        set: { [weak self] _ in self?.ranker.forget(row: row) }))
        }
        if picks.count > LearningSettingsPage.maxListed {
            let more = picks.count - LearningSettingsPage.maxListed
            fields.append(SettingsField(id: "more", label: "", kind: .info,
                                        get: { .string(more == 1 ? "And 1 older pick." : "And \(more) older picks.") }))
        }
        guard ranker.hasAnything else { return fields }
        // The label repeats the button's title, so the settings window leaves the label column
        // empty. The window asks before `set` runs (`SettingsField.confirmation`).
        fields.append(SettingsField(id: "reset", label: LearningSettingsPage.resetTitle,
                                    help: "Forgets every learned pick and how often each item was used. Abbreviations you assigned are kept; remove them in Index & Keywords > Keywords.",
                                    kind: .button(title: LearningSettingsPage.resetTitle),
                                    confirmation: LearningSettingsPage.resetQuestion,
                                    get: { .null },
                                    set: { [weak self] _ in self?.ranker.resetAll() }))
        return fields
    }

    func pane() -> SettingsPane {
        SettingsPane(id: LearningModule.moduleName, title: "Learning", symbol: "sparkles") { [self] in fields() }
    }
}
