import Foundation
import MonocleCore
import MonocleUI

/// The one subject Instant Send holds, for as long as the launcher shows it (SPEC 20: "never keep
/// it after the panel closes").
///
/// The launcher owns what is on screen (`LauncherController.subject`); this keeps what the subject
/// carries (all of its files, or its text) next to it. Every question asks `liveSubject` first, so
/// once the launcher has dropped the subject (Escape) nothing here acts on it any more, even
/// before `clear()` runs at close.
@MainActor
public final class InstantSendSession {
    /// The launcher's subject now. The app sets it to `{ launcher.subject }`.
    public var liveSubject: @MainActor () -> LauncherSubject? = { nil }

    private var current: (subject: LauncherSubject, contents: SubjectContents)?
    /// Folder destinations, listed once per subject (the first time an action list asks).
    private var destinations: [URL]?

    public init() {}

    /// What `begin` was given, whether or not the launcher still shows it. For tests and the log.
    public var heldSubject: LauncherSubject? { current?.subject }
    public var isHoldingSomething: Bool { current != nil }

    func begin(_ subject: LauncherSubject, _ contents: SubjectContents) {
        current = (subject, contents)
        destinations = nil
    }

    /// The panel closed: the subject, its contents and anything listed for it go.
    public func clear() {
        current = nil
        destinations = nil
    }

    /// The contents of the subject the launcher shows now, or nil.
    public var liveContents: SubjectContents? {
        guard let current, let live = liveSubject(), live.item.id == current.subject.item.id else { return nil }
        return current.contents
    }

    /// The contents behind `item` when it is the live subject; nil for any other item.
    public func contents(for item: Item) -> SubjectContents? {
        guard item.id.provider == InstantSendIDs.provider, let current, current.subject.item.id == item.id else { return nil }
        return liveContents
    }

    func folderDestinations(_ list: () -> [URL]) -> [URL] {
        if let destinations { return destinations }
        let fresh = list()
        if current != nil { destinations = fresh }
        return fresh
    }
}
