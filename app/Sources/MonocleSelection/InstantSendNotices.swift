import Foundation
import MonocleCore
import SelectionKit

/// Why a hold read nothing although something may have been selected: a permission is missing.
public struct PermissionNotice: Equatable, Sendable {
    public var permission: SelectionPermission
    public var status: PermissionStatus

    public init(permission: SelectionPermission, status: PermissionStatus) {
        self.permission = permission
        self.status = status
    }

    /// Automation can be asked for from the panel only while macOS has never asked (the
    /// system's question appears then). After a "Don't Allow", and for Accessibility, only
    /// System Settings can change it, so the row opens the right pane there.
    public var asksTheSystem: Bool {
        permission == .finderAutomation && (status == .notDetermined || status == .unknown)
    }

    /// The row: one line that says what is missing and what Return does, in the words of an
    /// action (title case, like the other rows), naming the place in System Settings.
    public var title: String {
        switch permission {
        case .finderAutomation:
            return asksTheSystem ? "Allow Monocle to See Your Finder Selection\u{2026}"
                                 : "Allow Monocle to Control Finder in Automation Settings\u{2026}"
        case .accessibility:
            return "Allow Monocle to Read Selected Text in Accessibility Settings\u{2026}"
        }
    }

    /// The next step, drawn as the row's trailing text (`LauncherController.secondaryText`): the
    /// system's question or the switch usually closes the panel and ends the hold.
    public var subtitle: String { "Then hold the shortcut again" }

    /// The System Settings pane that holds the switch.
    public var settingsPane: URL {
        switch permission {
        case .finderAutomation: return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
        case .accessibility: return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        }
    }

    public var symbol: String { "hand.raised" }
}

/// The explainer row (SPEC 20, "macOS asks once"): shown on the empty field after a hold that
/// needed a permission, until the panel closes. A provider like any other, so the launcher needs
/// nothing new to draw it: the app calls `indexChanged` when it appears.
@MainActor
public final class InstantSendNoticeProvider: Provider {
    public let id = InstantSendIDs.provider
    public private(set) var notice: PermissionNotice?
    static let itemKey = "permission"

    public init() {}

    func show(_ notice: PermissionNotice) { self.notice = notice }
    func clear() { notice = nil }

    public var item: Item? {
        guard let notice else { return nil }
        return Item(id: ItemID(provider: id, key: Self.itemKey), kind: InstantSendIDs.noticeKind, title: notice.title,
                    subtitle: notice.subtitle, icon: .symbol(notice.symbol))
    }

    public func query(_ query: Query, into results: inout [Candidate]) {
        // Only on the empty field: typing is the user moving on.
        guard query.keyword == nil, query.text.isEmpty, let item else { return }
        results.append(Candidate(item: item, score: ScoreScale.prefixMatch(queryLength: 1), pin: PinLevel.answer))
    }

    public func item(for id: ItemID) -> Item? { id == item?.id ? item : nil }
}

/// The explainer's one action, on Return: ask macOS (Automation never asked yet) or open the
/// Privacy & Security pane through the action host.
@MainActor
final class NoticeActions: ActionProvider {
    private let notices: InstantSendNoticeProvider
    private let permissions: any PermissionChecking

    init(notices: InstantSendNoticeProvider, permissions: any PermissionChecking) {
        self.notices = notices
        self.permissions = permissions
    }

    func actions(for context: ActionContext) -> [Action] {
        guard context.item.kind == InstantSendIDs.noticeKind, let notice = notices.notice else { return [] }
        if notice.asksTheSystem {
            let permissions = self.permissions
            return [Action(id: "instantSend.allow", title: "Allow\u{2026}", subtitle: notice.subtitle, icon: .symbol(notice.symbol),
                           isDefault: true, countsAsPick: false) { _ in
                // The system's own question ("Monocle wants access to control Finder"). It can
                // block until answered, so it is asked off the main thread; the panel closes.
                Task.detached { _ = await permissions.request(notice.permission) }
                return .dismiss
            }]
        }
        let pane = notice.settingsPane
        return [Action(id: "instantSend.openPrivacySettings", title: "Open Privacy & Security", subtitle: notice.subtitle,
                       icon: .symbol("gearshape"), isDefault: true, countsAsPick: false) { ctx in
            ctx.host.openURL(pane)
            return .dismiss
        }]
    }
}
