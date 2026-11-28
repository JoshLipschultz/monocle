import Foundation
import MonocleCore
import RunningAppsKit

/// Actions for a running-app row and for the two commands.
///
/// Switching, hiding and quitting go through the model's `AppControl`, not through
/// `ActionHost`: a row here is one process (a pid), which may be one of several copies of an
/// app or have no bundle on disk, and the kit re-checks that the process is still the same
/// one just before each call. `ActionHost` addresses an application by its bundle URL and has
/// no activate. Tests inject a recording control. Show in Finder goes through the host like
/// everywhere else.
@MainActor
final class RunningAppsActions: ActionProvider {
    private let provider: RunningAppsProvider
    /// The home folder, shown as "~" in Show in Finder's subtitle.
    private let home: String

    init(provider: RunningAppsProvider, home: String = NSHomeDirectory()) {
        self.provider = provider
        self.home = home
    }

    func actions(for context: ActionContext) -> [MonocleCore.Action] {
        let item = context.item
        if let command = RunningAppsProvider.command(for: item) { return [commandAction(command)] }
        guard item.kind == RunningAppsProvider.appKind, item.id.provider == provider.id else { return [] }
        return appActions(item: item, typed: context.query)
    }

    // MARK: One app

    private func appActions(item: Item, typed: String) -> [MonocleCore.Action] {
        let name = item.title
        let app = provider.liveApp(for: item)
        // "quit saf" then Return quits: under that keyword Quit is what was asked for.
        let quitIsDefault = RunningAppsProvider.keyword(inTypedText: typed) == RunningAppsProvider.quitKeyword
        let provider = self.provider

        func single(_ action: RunningAppAction, failure: String) -> @MainActor @Sendable (ActionContext) -> ActionOutcome {
            { _ in
                guard let app, let model = provider.model else { return .failed("“\(name)” is no longer running") }
                // Force Quit reaches this point only after the launcher asked (needsConfirmation).
                let report = model.execute(model.prepare(action, target: app), confirmed: true)
                return RunningAppsActions.outcome(of: report, name: name, failure: failure)
            }
        }

        var list = [
            MonocleCore.Action(id: "switchTo", title: "Switch To", subtitle: "Brings \(name) to the front",
                               icon: .symbol("macwindow.on.rectangle"), isDefault: !quitIsDefault,
                               perform: single(.switchTo, failure: "Could not switch to “\(name)”")),
        ]
        if app?.isHidden == true {
            list.append(MonocleCore.Action(id: "unhide", title: "Show", subtitle: "Shows \(name)’s windows again", icon: .symbol("eye"),
                                           perform: single(.unhide, failure: "“\(name)” could not be shown")))
        } else {
            list.append(MonocleCore.Action(id: "hide", title: "Hide", subtitle: "Hides \(name)’s windows", icon: .symbol("eye.slash"),
                                           perform: single(.hide, failure: "“\(name)” could not be hidden")))
        }
        // Quit and Force Quit are marked destructive: the launcher lists them after everything else.
        list.append(MonocleCore.Action(id: "quit", title: "Quit", subtitle: "Quits \(name); it can ask about unsaved changes first",
                                       icon: .symbol("xmark.circle"), isDefault: quitIsDefault,
                                       isDestructive: true,
                                       perform: single(.quit, failure: "“\(name)” did not accept the request to quit")))
        list.append(MonocleCore.Action(id: "forceQuit", title: "Force Quit", subtitle: "Ends \(name) at once; unsaved changes are lost",
                                       icon: .symbol("xmark.octagon"),
                                       needsConfirmation: true,
                                       confirmationMessage: RunningAppsText.forceQuitQuestion(name: name),
                                       confirmationDetail: RunningAppsText.forceQuitDetail,
                                       confirmationButton: "Force Quit",
                                       isDestructive: true, losesData: true,
                                       perform: single(.forceQuit, failure: "“\(name)” could not be forced to quit")))
        if let url = item.payload.fileURL {
            list.append(MonocleCore.Action(id: .showInFinder, title: "Show in Finder",
                                           subtitle: RunningAppsText.abbreviated(url.deletingLastPathComponent().path, home: home),
                                           icon: .symbol("folder")) { ctx in
                ctx.host.reveal(url)
                return .dismiss
            })
        }
        return list
    }

    // MARK: Commands

    private func commandAction(_ command: RunningAppsCommand) -> MonocleCore.Action {
        let provider = self.provider
        switch command {
        case .quitAllOthers:
            // The plan is frozen now: what the question lists is exactly what is quit. Apps that
            // quit in the meantime are skipped, apps launched in the meantime are left alone.
            let plan = provider.model?.prepare(.quitAllOthers)
            return MonocleCore.Action(id: "quitAllOthers", title: command.title,
                                      subtitle: plan.map(RunningAppsText.quitAllSummary) ?? "",
                                      icon: .symbol(command.symbol), isDefault: true,
                                      needsConfirmation: plan?.requiresConfirmation ?? false,
                                      confirmationMessage: plan.map(RunningAppsText.quitAllQuestion),
                                      confirmationDetail: plan.flatMap(RunningAppsText.quitAllDetail),
                                      confirmationButton: plan.map(RunningAppsText.quitAllButton),
                                      isDestructive: true) { _ in
                guard let plan, let model = provider.model else { return .failed("Running apps are not available yet") }
                guard plan.rejection == nil, !plan.targets.isEmpty else { return .failed("There are no other apps to quit") }
                let report = model.execute(plan, confirmed: true)      // the launcher has asked
                return RunningAppsActions.outcome(ofBulk: report, verb: "quit")
            }
        case .hideOthers:
            let summary = provider.model.map { RunningAppsText.hideOthersSummary($0.prepare(.hideOthers)) } ?? ""
            return MonocleCore.Action(id: "hideOthers", title: command.title, subtitle: summary,
                                      icon: .symbol(command.symbol), isDefault: true) { _ in
                guard let model = provider.model else { return .failed("Running apps are not available yet") }
                let plan = model.prepare(.hideOthers)
                guard plan.rejection == nil else { return .failed("There are no apps to hide") }
                // Nothing left to hide is not an error: the screen already looks as asked.
                return RunningAppsActions.outcome(ofBulk: model.execute(plan), verb: "hidden")
            }
        }
    }

    // MARK: Outcomes

    static func outcome(of report: ActionReport, name: String, failure: String) -> ActionOutcome {
        switch report.status {
        case .rejected(.targetIsLauncher): return .failed("Monocle cannot do that to itself")
        case .rejected, .declined: return .failed("“\(name)” is no longer running")
        case .executed:
            switch report.items.first?.outcome {
            case .done?: return .dismiss
            case .failed?: return .failed(failure)
            case .gone?, nil: return .failed("“\(name)” is no longer running")
            }
        }
    }

    static func outcome(ofBulk report: ActionReport, verb: String) -> ActionOutcome {
        guard report.status == .executed else { return .failed("Nothing was \(verb)") }
        let refused = report.items.filter { $0.outcome == .failed }.map(\.app.name)
        guard !refused.isEmpty else { return .dismiss }
        return .failed(RunningAppsText.list(refused) + " could not be \(verb)")
    }
}
