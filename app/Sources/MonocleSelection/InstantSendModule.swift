import Foundation
import MonocleCore
import MonocleUI
import SelectionKit

/// What the two Instant Send modules share, and what the app needs to wire the shortcut: one per
/// registrar, published as a service (`registrar.service(InstantSend.self)`).
@MainActor
public final class InstantSend {
    public let session = InstantSendSession()
    public let notices = InstantSendNoticeProvider()
    public let environment: InstantSendEnvironment

    public init(environment: InstantSendEnvironment) {
        self.environment = environment
    }
}

/// Instant Send, part one (SPEC 20). Registered **first** of all modules: the explainer row's
/// provider, its action, and the route that makes Return on an app or folder row send the live
/// subject there (it replaces the row's Open only while a subject is live; see
/// `InstantSendTargets.swift`).
public enum InstantSendModule: MonocleModule {
    public static let moduleName = "InstantSend"

    @MainActor public static func register(in registrar: ModuleRegistrar) {
        register(in: registrar, environment: InstantSendSystem.environment(registrar: registrar))
    }

    /// With the machine's side replaced (tests).
    @MainActor public static func register(in registrar: ModuleRegistrar, environment: InstantSendEnvironment) {
        let send = InstantSend(environment: environment)
        registrar.provide(InstantSend.self, send)
        registrar.add(provider: send.notices)
        registrar.setKindRank(0, for: InstantSendIDs.noticeKind)
        registrar.add(actions: NoticeActions(notices: send.notices, permissions: environment.permissions),
                      for: [InstantSendIDs.noticeKind])
        registrar.add(actions: SendToActions(session: send.session, environment: environment), for: [.app, .folder])
    }
}

/// Instant Send, part two: the subject's own action list (Tab on the subject, and typing while it
/// is shown): apps, folders, Claude and the actions for several items or text. Registered after
/// MonocleActions and MonocleAI, so their actions for a single file come first in the list.
public enum InstantSendTargetsModule: MonocleModule {
    public static let moduleName = "InstantSendTargets"

    @MainActor public static func register(in registrar: ModuleRegistrar) {
        // The first part made the shared state; without it there is no subject to act on.
        guard let send = registrar.service(InstantSend.self) else { return }
        registrar.add(actions: SubjectActions(session: send.session, environment: send.environment),
                      for: [.file, .folder, .text, InstantSendIDs.itemsKind])
    }
}
