import Foundation
import MonocleCore
import ClipboardKit

/// The history and, while the feature is on, the poller that feeds it. Shared by the provider,
/// the actions and the settings page.
///
/// Nothing exists until `start`: no folder, no pasteboard, no timer. After it:
/// - on: the history is opened (the folder is created with the kit's modes) and a poller is
///   made over a pasteboard from the environment's factory and started. What is on the
///   clipboard at that moment is not read; only later copies are;
/// - off: the poller is stopped and dropped together with its pasteboard. A history kept from
///   earlier is still opened, so its rows can be used and cleared, but if there is none on disk
///   nothing is created.
@MainActor
final class ClipboardStore {
    private let directory: URL
    private let clock: any MonocleClock
    private let environment: ClipboardEnvironment
    private(set) var options = ClipboardOptions()
    private(set) var history: ClipboardHistory?
    private var poller: ClipboardPoller?
    private var started = false
    /// Why the most recent copy was not kept, or nil when it was. For the settings page.
    private(set) var lastSkip: ClipboardSkipReason?
    /// The rows or the page's numbers changed.
    var onChange: (() -> Void)?

    init(directory: URL, clock: any MonocleClock, environment: ClipboardEnvironment) {
        self.directory = directory
        self.clock = clock
        self.environment = environment
    }

    var storageDirectory: URL { directory }
    /// True while copies are being recorded.
    var isRecording: Bool { poller?.isCapturing ?? false }
    /// Anything to show or clear.
    var hasItems: Bool { (history?.count ?? 0) > 0 }
    /// There is something Clear would remove: items, or a saved history that cannot be shown.
    var canClear: Bool {
        guard let history else { return false }
        switch history.loadReport.status {
        case .indexUnreadable, .unsupportedSchema: return true
        case .fresh, .loaded, .recovered, .storageUnavailable: return history.count > 0
        }
    }

    func start(options: ClipboardOptions) {
        started = true
        apply(options)
    }

    func stop() {
        started = false
        poller?.stop()
        poller = nil
    }

    /// Takes new settings. Before `start` they are only remembered.
    func apply(_ options: ClipboardOptions) {
        let before = (self.options, isRecording, history?.generation)
        self.options = options
        guard started else { return }
        if options.enabled {
            let history = openHistory()
            configure(history)
            if poller == nil {
                let made = ClipboardPoller(
                    pasteboard: environment.makePasteboard(), history: history, scheduler: environment.makeScheduler(),
                    configuration: environment.poller, sourceApp: environment.sourceApp,
                    onOutcome: { [weak self] outcome in
                        // The poller reports on its scheduler's thread: the main one in the app.
                        if Thread.isMainThread {
                            MainActor.assumeIsolated { self?.captured(outcome) }
                        } else {
                            Task { @MainActor in self?.captured(outcome) }
                        }
                    })
                poller = made
                made.start()            // takes the current change count as the baseline; reads no content
            }
        } else {
            poller?.stop()
            poller = nil
            lastSkip = nil
            // A history from when it was on stays usable. None on disk: nothing is created.
            if history == nil, FileManager.default.fileExists(atPath: directory.appendingPathComponent("index.json").path) {
                history = makeHistory()
            }
            if let history { configure(history) }
        }
        if before != (options, isRecording, history?.generation) { onChange?() }
    }

    private func makeHistory() -> ClipboardHistory {
        ClipboardHistory(directory: directory, configuration: options.configuration, clock: ClipboardClockAdapter(clock: clock))
    }

    private func openHistory() -> ClipboardHistory {
        if let history { return history }
        let made = makeHistory()
        history = made
        return made
    }

    private func configure(_ history: ClipboardHistory) {
        let wanted = options.configuration
        if history.configuration != wanted { history.updateConfiguration(wanted) }   // new limits apply at once
    }

    private func captured(_ outcome: CaptureOutcome) {
        if case .skipped(let reason) = outcome { lastSkip = reason } else { lastSkip = nil }
        onChange?()
    }

    /// Looks at the clipboard now instead of at the next tick (the launcher was just shown, and
    /// the newest copy should be in the list). Does nothing while the history is off.
    func pollNow() {
        _ = poller?.pollNow()
    }

    /// The launcher itself just wrote to the clipboard (an item was put back): that is not a new copy.
    func didWriteToPasteboard() {
        poller?.ignoreCurrentContents()
    }

    // MARK: Changes made by the user

    @discardableResult
    func setPinned(_ pinned: Bool, id: String) -> Bool {
        guard let history, history.setPinned(pinned, id: id) else { return false }
        onChange?()
        return true
    }

    @discardableResult
    func delete(id: String) -> Bool {
        guard let history, history.delete(id: id) else { return false }
        onChange?()
        return true
    }

    /// Deletes every item, pinned ones included. False when something could not be removed from disk.
    @discardableResult
    func clearAll() -> Bool {
        guard let history else { return true }
        let ok = history.clearAll(keepPinned: false)
        lastSkip = nil
        onChange?()
        return ok
    }

    /// One line for the settings page when the history cannot be kept as it should, or nil.
    var problem: String? {
        guard let history else { return nil }
        switch history.loadReport.status {
        case .storageUnavailable:
            return "The history folder could not be created, so nothing is being kept."
        case .indexUnreadable:
            return "The saved history could not be read, so it is not shown and nothing new is kept. Clearing the history starts it afresh."
        case .unsupportedSchema:
            return "The saved history was written by a newer version of Monocle, so it is not shown and nothing new is kept. Clearing the history starts it afresh."
        case .fresh, .loaded, .recovered:
            return history.lastPersistenceError == nil ? nil
                : "The history could not be saved to disk the last time it changed."
        }
    }
}
