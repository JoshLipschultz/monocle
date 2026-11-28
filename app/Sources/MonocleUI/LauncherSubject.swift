import MonocleCore

/// What Instant Send picked up (SPEC 20): the item to act on and the name the header shows for it
/// ("Report.pdf", "3 items", the first words of a text). `LauncherController.present(subject:)`
/// puts the launcher in the Instant Send state; `clearSubject()` and Escape drop it.
public struct LauncherSubject: Equatable, Sendable {
    public let item: Item
    public let title: String
    public init(item: Item, title: String) {
        self.item = item
        self.title = title
    }
}
