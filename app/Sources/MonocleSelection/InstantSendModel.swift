import Foundation
import MonocleCore
import MonocleUI
import SelectionKit

/// Ids and kinds of Instant Send (SPEC 20).
public enum InstantSendIDs {
    /// The provider of the permission explainer row, and the provider part of every subject's id.
    public static let provider: ProviderID = "instantSend"
    /// A subject of several files and folders ("3 items").
    public static let itemsKind = ItemKind("instantSend.items")
    /// The one-line explainer shown when a permission is missing.
    public static let noticeKind = ItemKind("instantSend.permission")
}

/// One file or folder that was picked up.
public struct SubjectFile: Equatable, Sendable {
    public var url: URL
    public var isDirectory: Bool
    public init(url: URL, isDirectory: Bool) {
        self.url = url
        self.isDirectory = isDirectory
    }
    public var name: String { url.lastPathComponent }
}

/// What a subject carries. Kept only while its subject is on screen (`InstantSendSession`).
public enum SubjectContents: Equatable, Sendable {
    case files([SubjectFile])
    case text(String)

    public var files: [SubjectFile] {
        if case .files(let f) = self { return f }
        return []
    }

    /// How the subject is named in a sentence: “Report.pdf”, “3 items”, “the text”.
    public var quotedName: String {
        switch self {
        case .files(let f) where f.count == 1: return "\u{201C}\(f[0].name)\u{201D}"
        case .files(let f): return "\(f.count) items"
        case .text: return "the text"
        }
    }
}

/// Turns what the coordinator read into the launcher's subject. Pure: no disk access (whether a
/// URL is a folder is decided before, off the main thread, by `classify`).
public enum InstantSendSubjects {
    /// The subject for a read selection, or nil when nothing usable was read. `hold` makes the id
    /// unique per hold; the id never contains a path or the text, so nothing of the selection can
    /// reach the learning store through a pick.
    public static func make(item: SelectedItem, displayTitle: String, symbolName: String, files: [SubjectFile],
                            hold: UInt64) -> (subject: LauncherSubject, contents: SubjectContents)? {
        let id = ItemID(provider: InstantSendIDs.provider, key: "hold-\(hold)")
        switch item.normalized {
        case .none:
            return nil
        case .text(let text):
            let row = Item(id: id, kind: .text, title: displayTitle, icon: .symbol(symbolName), payload: .text(text))
            return (LauncherSubject(item: row, title: displayTitle), .text(text))
        case .files:
            guard !files.isEmpty else { return nil }
            if files.count == 1 {
                let f = files[0]
                let row = Item(id: id, kind: f.isDirectory ? .folder : .file, title: f.name,
                               icon: .fileIcon(path: f.url.path), payload: .file(f.url))
                return (LauncherSubject(item: row, title: displayTitle, files: attachments(files)), .files(files))
            }
            let title = "\(files.count) items"
            let row = Item(id: id, kind: InstantSendIDs.itemsKind, title: title, icon: .symbol("doc.on.doc"))
            return (LauncherSubject(item: row, title: title, files: attachments(files)), .files(files))
        }
    }

    /// The files as ask mode's chips (`LauncherSubject.files`).
    static func attachments(_ files: [SubjectFile]) -> [AskAttachment] {
        files.map { AskAttachment(url: $0.url, isFolder: $0.isDirectory) }
    }

    /// The files of a read selection with whether each is a folder. A package (an app, an
    /// .rtfd) is a file here, as Finder shows it, even when Finder hands it over with a trailing
    /// slash: `isDirectory` decides, not the URL's spelling. Touches the disk through
    /// `isDirectory`, so it runs off the main thread.
    public static func classify(_ item: SelectedItem, isDirectory: (URL) -> Bool) -> [SubjectFile] {
        guard case .files(let urls) = item.normalized else { return [] }
        return urls.map { SubjectFile(url: $0, isDirectory: isDirectory($0)) }
    }
}

/// The "instantSendText" setting (`Settings.instantSendText`): whether Instant Send may read the
/// selected text of other apps through Accessibility (SPEC 20, off by default). Read once per
/// hold, never on a keystroke.
public enum InstantSendSettings {
    public static func textFromOtherApps(_ settings: Settings) -> Bool { settings.instantSendText }
}
