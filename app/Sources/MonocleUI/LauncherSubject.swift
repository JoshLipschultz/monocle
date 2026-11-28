import MonocleCore

/// What Instant Send picked up (SPEC 20): the item to act on and the name the header shows for it
/// ("Report.pdf", "3 items", the first words of a text). `LauncherController.present(subject:)`
/// puts the launcher in the Instant Send state; `clearSubject()` and Escape drop it.
public struct LauncherSubject: Equatable, Sendable {
    public let item: Item
    public let title: String
    /// Every file and folder the subject carries, in the order picked up; empty for text. A
    /// subject of several items has no file payload of its own ("3 items"), so ask mode takes
    /// its chips from here (wave 5 merge). Dropped with the subject when the panel closes.
    public let files: [AskAttachment]
    public init(item: Item, title: String, files: [AskAttachment] = []) {
        self.item = item
        self.title = title
        self.files = files
    }

    /// The chips the subject brings into ask mode: its files, or the item itself when it is one
    /// file or folder. Empty for text.
    public var attachments: [AskAttachment] {
        if !files.isEmpty { return files }
        return AskAttachment(item: item).map { [$0] } ?? []
    }
}
