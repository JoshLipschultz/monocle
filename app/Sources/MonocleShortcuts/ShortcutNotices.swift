import Foundation
import MonocleCore

/// How a run that ended in the background tells the user (design/WAVE6.md, shortcuts-items).
///
/// Since the Wave 6 merge review a run started from the launcher reports its failure through
/// the action's `ActionContext.updateNotice` instead (`ShortcutRuns.start`): the launcher shows
/// it on the next show over whatever that show opens on, kept input included. The failure rows
/// below are for a run with no launcher to report to; text results are always rows.
///
/// The panel hides as soon as Return starts a run, so the launcher's own notice line, which
/// belongs to an action's outcome while the panel is open, cannot carry it. These are rows on the
/// empty field instead, as Instant Send's permission explainer is:
/// - a **failure** shows on the next show of the panel ('“Resize Images” failed', with why in
///   its trailing text; Return opens the shortcut in Shortcuts), and is gone on the show after.
///   When the panel was opened again during the run it is offered on that show as well, since
///   the panel may be up when the run ends. The provider cannot tell whether the panel is still
///   up (there is no hide hook, and results are redrawn while hidden), so the next show keeps
///   it too: seeing a failure twice is better than never;
/// - a **text result** shows only while the panel has been opened again during the run (Return
///   copies it). With the panel hidden it is dropped: it is copied only when the user chose
///   "Run and Copy Result".
@MainActor
final class ShortcutNotices {
    enum Kind: Equatable { case failure(reason: String), result(String) }

    struct Notice: Equatable {
        var shortcut: ShortcutEntry
        var kind: Kind
        /// The shows of the panel (`showCount`) during which the row is offered.
        var shows: ClosedRange<Int>
    }

    /// How many times the panel has been shown. A run remembers the value it started at.
    private(set) var showCount = 0
    private(set) var notices: [Notice] = []
    /// The rows changed while the panel may be showing: the provider tells the host.
    var onChange: (@MainActor () -> Void)?

    /// The panel was shown: notices whose shows are over go.
    func launcherDidShow() {
        showCount += 1
        notices.removeAll { $0.shows.upperBound < showCount }
    }

    /// The notices to offer on this show.
    var current: [Notice] { notices.filter { $0.shows.contains(showCount) } }

    func postFailure(_ shortcut: ShortcutEntry, reason: String, runStartedAtShow started: Int) {
        // Shown again since the run started: the panel may be up now, so offer it there too,
        // and on the next show in case it was hidden again before the run ended.
        let first = showCount > started ? showCount : showCount + 1
        replace(Notice(shortcut: shortcut, kind: .failure(reason: reason), shows: first...(showCount + 1)))
    }

    func postResult(_ shortcut: ShortcutEntry, output: String, runStartedAtShow started: Int) {
        guard showCount > started else { return }
        replace(Notice(shortcut: shortcut, kind: .result(output), shows: showCount...showCount))
    }

    func dismiss(identifier: String) {
        notices.removeAll { $0.shortcut.identifier == identifier }
        onChange?()
    }

    /// One notice per shortcut: the latest run's.
    private func replace(_ notice: Notice) {
        notices.removeAll { $0.shortcut.identifier == notice.shortcut.identifier }
        notices.append(notice)
        onChange?()
    }

    /// The first line of a result, as the row's title.
    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first { $0.contains(where: { !$0.isWhitespace }) } ?? ""
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 120 ? String(trimmed.prefix(120)) + "\u{2026}" : trimmed
    }
}
