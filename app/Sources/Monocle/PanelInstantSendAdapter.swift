import MonocleCore
import MonocleSelection
import MonocleUI

/// The panel and the launcher as Instant Send sees them (`InstantSendPanel`).
@MainActor
final class PanelInstantSendAdapter: InstantSendPanel {
    private let panel: PanelController

    init(panel: PanelController) { self.panel = panel }

    var isVisible: Bool { panel.isVisible }
    func toggle(handlerEntry: Double, eventAgeMs: Double?) { panel.toggle(handlerEntry: handlerEntry, eventAgeMs: eventAgeMs) }
    func present(subject: LauncherSubject) { panel.launcher.present(subject: subject) }
    func clearSubject() { panel.launcher.clearSubject() }
    func noticesChanged() { panel.launcher.indexChanged(InstantSendIDs.provider) }
    func present(notice: ActionNotice) { panel.launcher.present(notice: notice) }
}
