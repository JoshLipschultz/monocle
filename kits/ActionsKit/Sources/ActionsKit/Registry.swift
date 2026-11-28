import Foundation

/// Actions keyed by item kind, plus the default-action rule per kind.
///
/// A value type: build it once at launch (`ActionRegistry.standard()`), let
/// other modules add to it, then share the finished copy freely across
/// actors. Lookups never lock.
public struct ActionRegistry: Sendable {
    private struct Entry: Sendable {
        var actions: [Action] = []
        var defaultRule: [ActionID] = []
    }

    private var entries: [ItemKind: Entry] = [:]

    /// An empty registry.
    public init() {}

    /// A registry holding the built-in app, file and folder catalogues.
    public static func standard() -> ActionRegistry {
        var r = ActionRegistry()
        StandardActions.install(into: &r)
        return r
    }

    // MARK: Building

    /// Add an action for a kind. Registration order is the tie-break order of
    /// the list. Registering an id that already exists for the kind replaces
    /// that action in place (same position) and returns `true`.
    @discardableResult
    public mutating func register(_ action: Action, for kind: ItemKind) -> Bool {
        var entry = entries[kind] ?? Entry()
        defer { entries[kind] = entry }
        if let i = entry.actions.firstIndex(where: { $0.id == action.id }) {
            entry.actions[i] = action
            return true
        }
        entry.actions.append(action)
        return false
    }

    public mutating func register(_ actions: [Action], for kind: ItemKind) {
        for a in actions { register(a, for: kind) }
    }

    /// Remove an action. Returns whether it was present.
    @discardableResult
    public mutating func unregister(_ id: ActionID, for kind: ItemKind) -> Bool {
        guard var entry = entries[kind], let i = entry.actions.firstIndex(where: { $0.id == id }) else { return false }
        entry.actions.remove(at: i)
        entries[kind] = entry
        return true
    }

    /// The default-action rule: ids in order of preference. Return runs the
    /// first one that is registered, available for the context and supported
    /// by the environment. Ids not (yet) registered are skipped, not an error.
    public mutating func setDefaultRule(_ ids: [ActionID], for kind: ItemKind) {
        entries[kind, default: Entry()].defaultRule = ids
    }

    public func defaultRule(for kind: ItemKind) -> [ActionID] {
        entries[kind]?.defaultRule ?? []
    }

    // MARK: Reading

    /// Kinds with at least one action, sorted by name.
    public var kinds: [ItemKind] {
        entries.filter { !$0.value.actions.isEmpty }.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// Every action registered for a kind, unfiltered, in registration order.
    public func allActions(for kind: ItemKind) -> [Action] {
        entries[kind]?.actions ?? []
    }

    public func action(_ id: ActionID, for kind: ItemKind) -> Action? {
        entries[kind]?.actions.first { $0.id == id }
    }

    /// The action Return runs for this item, or nil when none applies
    /// (unknown kind, item gone, nothing in the rule is available).
    public func defaultAction(for context: ItemContext, capabilities: ActionCapabilities = .all) -> Action? {
        guard let entry = entries[context.kind] else { return nil }
        for id in entry.defaultRule {
            if let a = entry.actions.first(where: { $0.id == id }),
               capabilities.isSuperset(of: a.requires),
               a.isAvailable(for: context) {
                return a
            }
        }
        return nil
    }

    /// The Tab list for an item: available actions only, ordered
    /// 1. the default action,
    /// 2. non-destructive actions by descending usage score (ties and the
    ///    no-usage case keep registration order),
    /// 3. destructive actions (Quit, Force Quit, Move to Trash), always in
    ///    registration order so they never move under the user's finger.
    ///
    /// Cost: one pass over the kind's actions (a closure call and at most one
    /// usage lookup each), one small sort, two array allocations. Runs once
    /// per Tab press, not per keystroke; measured at a few microseconds.
    public func actions(
        for context: ItemContext,
        capabilities: ActionCapabilities = .all,
        usage: (any UsageScoring)? = nil
    ) -> [Action] {
        guard let entry = entries[context.kind] else { return [] }
        let defaultID = defaultAction(for: context, capabilities: capabilities)?.id

        // (group, score, registration index)
        var keyed: [(group: UInt8, score: Double, index: Int)] = []
        keyed.reserveCapacity(entry.actions.count)
        for (i, a) in entry.actions.enumerated() {
            guard capabilities.isSuperset(of: a.requires), a.isAvailable(for: context) else { continue }
            if a.id == defaultID {
                keyed.append((0, 0, i))
            } else if a.isDestructive {
                keyed.append((2, 0, i))
            } else {
                var s = usage?.score(for: a.id, kind: context.kind) ?? 0
                if s.isNaN { s = 0 }
                keyed.append((1, s, i))
            }
        }
        keyed.sort { l, r in
            if l.group != r.group { return l.group < r.group }
            if l.score != r.score { return l.score > r.score }
            return l.index < r.index
        }
        var out: [Action] = []
        out.reserveCapacity(keyed.count)
        for k in keyed { out.append(entry.actions[k.index]) }
        return out
    }
}
