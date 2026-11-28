import AppKit
import MonocleCore

/// The item the panel is acting on in its Instant Send state (SPEC 20): what was selected when the
/// Monocle shortcut was pressed and held, as one row's worth of data, and the title the header
/// shows for it ("Report.pdf", "3 items", the first words of the text).
public struct LauncherSubject: Equatable, Sendable {
    public let item: Item
    public let title: String
    public init(item: Item, title: String) {
        self.item = item
        self.title = title
    }
}

// STUB: replaced by the rows workstream at merge
//
// The Instant Send workstream only calls these three; the rows workstream owns their real
// behaviour (the header with the subject's icon and name and the "send" badge, Tab listing the
// subject's actions, typing searching for where to send it, Escape dropping it). Until then the
// subject is only remembered, so the composition root and the tests have something to call.
extension LauncherController {
    /// The panel in its Instant Send state (SPEC 20). STUB: remembers the subject only.
    public func present(subject: LauncherSubject) {
        objc_setAssociatedObject(self, &LauncherSubjectStub.key, LauncherSubjectStub(subject), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// Drops the subject (Escape, the panel closing). STUB: forgets it.
    public func clearSubject() {
        objc_setAssociatedObject(self, &LauncherSubjectStub.key, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    /// The subject on screen, or nil. STUB: what `present(subject:)` was last given.
    public var subject: LauncherSubject? {
        (objc_getAssociatedObject(self, &LauncherSubjectStub.key) as? LauncherSubjectStub)?.subject
    }
}

// STUB: replaced by the rows workstream at merge
private final class LauncherSubjectStub {
    nonisolated(unsafe) static var key: UInt8 = 0
    let subject: LauncherSubject
    init(_ subject: LauncherSubject) { self.subject = subject }
}
