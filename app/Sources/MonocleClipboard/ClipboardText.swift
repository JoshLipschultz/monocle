import Foundation
import MonocleCore
import ClipboardKit

/// How a history item reads as a row: the kit's one-line title, and under it what it is, when
/// it was copied and from which application.
enum ClipboardText {
    static func item(_ item: ClipboardItem, now: Date) -> Item {
        Item(id: ItemID(provider: ClipboardProvider.providerID, key: item.id), kind: .clipboard,
             title: item.title, subtitle: subtitle(item, now: now), icon: icon(item))
    }

    /// "Pinned · Text · 5 minutes ago · Safari"
    static func subtitle(_ item: ClipboardItem, now: Date) -> String {
        var parts: [String] = []
        if item.isPinned { parts.append("Pinned") }
        parts.append(kindName(item))
        parts.append(age(of: item.date, now: now))
        if let app = item.sourceApp {
            let name = app.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            parts.append(name.isEmpty ? app.bundleID : name)
        }
        return parts.joined(separator: " · ")
    }

    static func kindName(_ item: ClipboardItem) -> String {
        switch item.kind {
        case .text, .richText: return "Text"
        case .files: return item.filePaths.count == 1 ? "File" : "\(item.filePaths.count) Files"
        case .image: return "Image"
        }
    }

    static func icon(_ item: ClipboardItem) -> ItemIcon {
        switch item.kind {
        case .text, .richText: return .symbol("doc.plaintext")
        case .files:
            if item.filePaths.count == 1, let path = item.filePaths.first { return .fileIcon(path: path) }
            return .symbol("doc.on.doc.fill")
        case .image: return .symbol("photo")
        }
    }

    /// How long ago, in whole units of elapsed time. A clock that stepped back reads as "Just now".
    static func age(of date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds.isFinite, seconds >= 60 else { return "Just now" }
        let minutes = Int(min(seconds, 4e9)) / 60
        if minutes < 60 { return minutes == 1 ? "1 minute ago" : "\(minutes) minutes ago" }
        let hours = minutes / 60
        if hours < 24 { return hours == 1 ? "1 hour ago" : "\(hours) hours ago" }
        let days = hours / 24
        if days == 1 { return "Yesterday" }
        if days < 60 { return "\(days) days ago" }
        if days < 730 { return "\(days / 30) months ago" }
        return "\(days / 365) years ago"
    }

    /// "1 item", "12 items".
    static func count(_ n: Int, _ noun: String) -> String { n == 1 ? "1 \(noun)" : "\(n) \(noun)s" }

    /// A path with the home folder as "~". Works on the strings only: nothing is looked up.
    static func abbreviated(_ path: String, home: String = NSHomeDirectory()) -> String {
        guard !home.isEmpty, home != "/" else { return path }
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
