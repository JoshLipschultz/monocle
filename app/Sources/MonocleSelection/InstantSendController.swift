import Foundation
import MonocleCore
import MonocleUI
import SelectionKit

/// The panel as Instant Send sees it. The app adapts `PanelController` and `LauncherController`;
/// tests pass a recording fake (no window is ever made).
@MainActor
public protocol InstantSendPanel: AnyObject {
    var isVisible: Bool { get }
    /// What a press of the shortcut has always done: show the panel (timed from `handlerEntry`),
    /// or hide it when it is showing.
    func toggle(handlerEntry: Double, eventAgeMs: Double?)
    /// The panel in its Instant Send state (SPEC 20).
    func present(subject: LauncherSubject)
    func clearSubject()
    /// The explainer row appeared or went: the launcher asks `InstantSendNoticeProvider` again.
    func noticesChanged()
    /// A hold that could not read says why in the launcher (`LauncherController.present(notice:)`).
    func present(notice: ActionNotice)
}

public extension InstantSendPanel {
    func present(notice: ActionNotice) {}
}

/// Press and hold the shortcut to act on what is selected (SPEC 20), over SelectionKit.
///
/// **A tap is what it always was.** The press goes straight to `panel.toggle` with the press's
/// own stamps, before anything else happens, so the panel shows on the key going down exactly as
/// before and the "show" interval (SPEC 3 row 1) is unchanged. Only then is the frontmost app
/// noted and the press handed to the `HoldDetector`, which costs one timer that a quick release
/// cancels. A tap reads nothing.
///
/// **A hold** (the key still down after 0.3 s): the panel is already up. The selection of the app
/// that was frontmost at the press is read by `SelectionCoordinator` in a task, off the main
/// thread and within its deadline (250 ms), and the result becomes the launcher's subject:
/// files and folders with their own icons, several of them as "3 items", or text. If a
/// permission is missing, a one-line explainer row says so and Return on it asks macOS or opens
/// the right Privacy & Security pane. Nothing selected, a timeout or an excluded app: the
/// launcher simply stays as it is.
///
/// **Closing the panel** cancels the read, resets the detector (which revokes the hold's token,
/// so a read still under way is dropped) and drops the subject and its contents.
@MainActor
public final class InstantSendController {
    public let detector: HoldDetector
    public let session: InstantSendSession
    public let notices: InstantSendNoticeProvider
    private let coordinator: SelectionCoordinator
    private let frontmost: any FrontmostAppProviding
    private let panel: any InstantSendPanel
    private let readsText: @MainActor () -> Bool
    private let isDirectory: @Sendable (URL) -> Bool
    /// A Finder denial seen before (SPEC 24): a later hold that gets no answer still says why.
    public let finderDenial: FinderDenialMemory

    /// The app that was frontmost when the key went down; kept only until the press ends.
    private var pressApp: SourceApp?
    private var lastPressTime: TimeInterval?
    /// Bumped whenever an answer on its way must be dropped (panel closed, hold retracted).
    private var generation: UInt64 = 0
    /// The read under way, if any. Internal so tests can await it.
    private(set) var readTask: Task<Void, Never>?
    /// How the last hold's read ended (for the log and the tests). Never the selection itself.
    public private(set) var lastStatus: SelectionStatus?
    /// Where a line about each hold goes: statuses only, never what was selected.
    public var log: (String) -> Void = { Log.line($0) }

    public init(coordinator: SelectionCoordinator, frontmost: any FrontmostAppProviding, panel: any InstantSendPanel,
                session: InstantSendSession, notices: InstantSendNoticeProvider,
                readsText: @escaping @MainActor () -> Bool, isDirectory: @escaping @Sendable (URL) -> Bool,
                finderDenial: FinderDenialMemory = FinderDenialMemory(),
                holdConfiguration: HoldConfiguration = HoldConfiguration(), clock: any HoldClock = SystemUptimeClock(),
                scheduler: any HoldScheduler = MainQueueHoldScheduler()) {
        self.coordinator = coordinator
        self.finderDenial = finderDenial
        self.frontmost = frontmost
        self.panel = panel
        self.session = session
        self.notices = notices
        self.readsText = readsText
        self.isDirectory = isDirectory
        detector = HoldDetector(configuration: holdConfiguration, clock: clock, scheduler: scheduler)
        detector.onEvent = { [weak self] event in self?.handle(event) }
    }

    // MARK: The shortcut

    /// The shortcut went down. `eventTime` is the event's own stamp (seconds since start-up).
    public func hotkeyPressed(handlerEntry: Double, eventAgeMs: Double?, eventTime: TimeInterval?) {
        // A repeat of a key that is still down (if the system repeats hot keys at all) is not a
        // new press: it neither toggles the panel nor restarts the hold.
        if detector.isKeyDown, let last = lastPressTime, let t = eventTime,
           t - last >= 0, t - last <= detector.configuration.lostReleaseGap {
            lastPressTime = t
            detector.pressed(at: t)
            return
        }
        lastPressTime = eventTime
        let wasVisible = panel.isVisible
        // First and unchanged: today's tap. Nothing runs before it.
        panel.toggle(handlerEntry: handlerEntry, eventAgeMs: eventAgeMs)
        if wasVisible || !panel.isVisible {
            // This press closed the panel (`panelDidHide` cleans up once its fade is over, or
            // straight away if the next press shows it first). The detector sees
            // the press and forgets it at once, so holding on does not open anything.
            detector.pressed(at: eventTime)
            detector.reset()
            return
        }
        // At press time, after the panel is up (it never activates Monocle, so the user's app
        // is still frontmost). Not the selection: that is read only once the hold is recognised.
        pressApp = frontmost.frontmostApp()
        detector.pressed(at: eventTime)
    }

    /// The shortcut came back up.
    public func hotkeyReleased(eventTime: TimeInterval?) {
        detector.released(at: eventTime)
    }

    /// The shortcut was unregistered, suspended or changed: no release will come for a key
    /// that was down.
    public func hotkeyKeyStateLost() {
        cancelRead()
        detector.forgetKeyState()
        pressApp = nil
        lastPressTime = nil
    }

    // MARK: The panel

    /// The panel was ordered out, by any path. Nothing picked up survives it (SPEC 20).
    public func panelDidHide() {
        cancelRead()
        detector.reset()            // ends a hold with .reset and revokes its token
        pressApp = nil
        if session.isHoldingSomething {
            session.clear()
            panel.clearSubject()
        }
        if notices.notice != nil {
            notices.clear()
            panel.noticesChanged()  // the launcher's reset ran before this; take the row out again
        }
    }

    // MARK: Hold events

    private func handle(_ event: HoldEvent) {
        switch event {
        case .tap:
            pressApp = nil
        case .holdBegan(let token):
            beginRead(token)
        case .holdEnded(_, _, .retracted):
            // The "hold" was a tap whose release was queued behind a busy main thread: the token
            // is revoked, so nothing is read; whatever already arrived goes.
            cancelRead()
            pressApp = nil
            if session.isHoldingSomething {
                session.clear()
                panel.clearSubject()
            }
            if notices.notice != nil {
                notices.clear()
                panel.noticesChanged()
            }
        case .holdEnded(_, _, .lostRelease), .holdEnded(_, _, .reset):
            cancelRead()
            pressApp = nil
        case .holdEnded:
            // Released after the threshold: the panel stays, with whatever the read brings.
            pressApp = nil
        }
    }

    private func beginRead(_ token: HoldToken) {
        guard panel.isVisible else {
            detector.reset()
            return
        }
        cancelRead()
        let app = pressApp
        let settings = SelectionSettings(textFromOtherAppsEnabled: readsText())
        let coordinator = self.coordinator
        let isDirectory = self.isDirectory
        let gen = generation
        readTask = Task { [weak self] in
            let result = await InstantSendController.read(coordinator: coordinator, token: token, app: app,
                                                          settings: settings, isDirectory: isDirectory)
            self?.finish(result.outcome, files: result.files, app: app, token: token, generation: gen)
        }
    }

    /// Off the main thread: the coordinator's read (bounded by its deadline) and, for files,
    /// whether each is a folder.
    nonisolated private static func read(coordinator: SelectionCoordinator, token: HoldToken, app: SourceApp?,
                                         settings: SelectionSettings, isDirectory: @Sendable (URL) -> Bool) async
        -> (outcome: SelectionOutcome, files: [SubjectFile]) {
        let outcome = await coordinator.readSelection(for: token, frontmost: app, settings: settings)
        guard outcome.status == .read, !Task.isCancelled else { return (outcome, []) }
        return (outcome, InstantSendSubjects.classify(outcome.item, isDirectory: isDirectory))
    }

    private func finish(_ outcome: SelectionOutcome, files: [SubjectFile], app: SourceApp?, token: HoldToken,
                        generation gen: UInt64) {
        lastStatus = outcome.status
        guard gen == generation, !Task.isCancelled, !token.isRevoked, panel.isVisible else {
            log("instant send: answer dropped (\(InstantSendController.describe(outcome.status)))")
            return
        }
        readTask = nil
        log("instant send: \(InstantSendController.describe(outcome.status))")
        let fromFinder = outcome.source?.hasBundleID(SelectionConfiguration.finderBundleID) ?? false
        switch outcome.status {
        case .read, .nothingSelected:
            // Finder answered: whatever it refused before, it allows now.
            if fromFinder { finderDenial.clear() }
        default:
            break
        }
        switch outcome.status {
        case .read:
            guard let made = InstantSendSubjects.make(item: outcome.item, displayTitle: outcome.displayTitle,
                                                      symbolName: outcome.symbolName, files: files, hold: token.id) else { return }
            // Held text that is a calculation comes back with its answer for the header (one parse).
            let shown = session.begin(made.subject, made.contents, sourceApp: app?.name)
            panel.present(subject: shown)
        case .permissionNeeded(let permission, let status):
            let explainer = PermissionNotice(permission: permission, status: status)
            if permission == .finderAutomation, !explainer.asksTheSystem {
                // Refused: only System Settings can change it. Said as a failure with its fix,
                // not an empty launcher, and remembered for holds that get no answer at all.
                finderDenial.record()
                panel.present(notice: FinderDenialMemory.notice())
                return
            }
            notices.show(explainer)
            panel.noticesChanged()
        case .timedOut where fromFinder && finderDenial.isRemembered:
            // No answer, and macOS refused the last time: the likeliest reason, said honestly.
            panel.present(notice: FinderDenialMemory.notice())
        default:
            // Nothing selected, timed out, skipped (Monocle itself, a password manager, text
            // reading off): the launcher stays as it is.
            break
        }
    }

    private func cancelRead() {
        generation &+= 1
        readTask?.cancel()
        readTask = nil
    }

    /// A status in a few words for the log, without anything that was selected.
    static func describe(_ status: SelectionStatus) -> String {
        switch status {
        case .read: return "read"
        case .nothingSelected: return "nothing selected"
        case .skipped(let reason): return "skipped (\(reason))"
        case .permissionNeeded(let p, let s): return "permission needed (\(p), \(s))"
        case .timedOut: return "timed out"
        case .cancelled: return "cancelled"
        case .failed(let e): return "failed (\(e))"
        case .tokenRejected: return "token rejected"
        }
    }
}
