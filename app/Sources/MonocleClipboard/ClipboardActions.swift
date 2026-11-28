import Foundation
import MonocleCore
import ClipboardKit

/// What the launcher can put back on the clipboard for one item.
///
/// The kit answers `pasteboardRepresentations(for:)` with a list of (type, data). `ActionHost`
/// has two ways to write to the clipboard, a string and one file, so the list is mapped onto
/// one of them here, in one place, and everything else follows from it:
/// - a list with a file URL and exactly one path: that file, as Finder's Copy would put it;
/// - any other list with plain text (text, or the paths of several files, one per line): the text.
///
/// **Frozen-interface limit (reported, not patched around).** RTF, HTML and image data in the
/// list cannot be written through the host, and neither can several files as files. So the
/// module does not capture formatted text or images at all (`ClipboardOptions.configuration`),
/// and several files copied together go back as their paths. An
/// `ActionHost.writeToPasteboard([(type, data)])` would lift all three.
enum ClipboardRestore: Equatable {
    case text(String)
    case file(URL)

    static func plan(for representations: [PasteboardRepresentation]) -> ClipboardRestore? {
        func data(_ type: String) -> Data? { representations.first { $0.type == type }?.data }
        if data(PasteboardType.fileURL) != nil, let plist = data(PasteboardType.legacyFilenames),
           let paths = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil) as? [String],
           paths.count == 1, let path = paths.first {
            return .file(URL(fileURLWithPath: path))
        }
        if let text = data(PasteboardType.plainText) { return .text(String(decoding: text, as: UTF8.self)) }
        return nil
    }

    /// Exactly one write, through the host.
    @MainActor func write(to host: any ActionHost) {
        switch self {
        case .text(let text): host.copyToPasteboard(text)
        case .file(let url): host.copyFile(url)
        }
    }
}

/// The actions of a history row and of the two commands. Everything that leaves the launcher
/// goes through `ActionContext.host`; pinning, deleting and clearing change the module's own store.
@MainActor
final class ClipboardActions: ActionProvider {
    static let copyID: ActionID = "clipboard.copy"
    static let copyPathID: ActionID = "clipboard.copyPath"
    static let pinID: ActionID = "clipboard.pin"
    static let deleteID: ActionID = "clipboard.delete"
    static let showID: ActionID = "clipboard.show"
    static let clearID: ActionID = "clipboard.clear"

    static let goneMessage = "This item is no longer in the clipboard history"
    static let clearFailedMessage = "The clipboard history could not be deleted from disk"

    private let store: ClipboardStore

    init(store: ClipboardStore) { self.store = store }

    func actions(for context: ActionContext) -> [Action] {
        let id = context.item.id
        guard id.provider == ClipboardProvider.providerID else { return [] }
        if context.item.kind == ClipboardProvider.commandKind {
            switch ClipboardProvider.Command.allCases.first(where: { $0.itemID == id }) {
            case .show: return [showAction()]
            case .clear: return [clearAction()]
            case nil: return []
            }
        }
        guard context.item.kind == .clipboard, let item = store.history?.item(id: id.key) else { return [] }
        // Copying from the plain list ("clip " and nothing more) teaches the ranker nothing: that
        // list is in order of time, and a pick must not move an old item above newer copies.
        // After a filter text the pick counts, so "clip inv" can come to mean the invoice.
        let filtered = !(ClipboardProvider.filterText(in: context.query) ?? "").isEmpty
        return itemActions(item, copyCountsAsPick: filtered)
    }

    // MARK: A history row

    private func itemActions(_ item: ClipboardItem, copyCountsAsPick: Bool) -> [Action] {
        let store = self.store, key = item.id
        let files = item.kind == .files ? item.filePaths : []
        var list: [Action] = []

        // Said once, here, instead of on every row: Return copies, the user pastes.
        let title: String, subtitle: String
        switch (item.kind, files.count) {
        case (.files, 1):
            (title, subtitle) = ("Copy File", "Copies to the clipboard; press ⌘V to paste")
        case (.files, _):
            // Several files cannot be put back as files (see ClipboardRestore), and the row says so.
            (title, subtitle) = ("Copy Paths", "Copies the \(files.count) paths as text; press ⌘V to paste")
        case (.image, _):
            (title, subtitle) = ("Copy Image", "Copies to the clipboard; press ⌘V to paste")
        default:
            (title, subtitle) = ("Copy Text", "Copies to the clipboard; press ⌘V to paste")
        }
        list.append(Action(id: Self.copyID, title: title, subtitle: subtitle, icon: .symbol("doc.on.doc"), isDefault: true,
                           countsAsPick: copyCountsAsPick) { ctx in
            guard let history = store.history,
                  let plan = ClipboardRestore.plan(for: history.pasteboardRepresentations(for: key)) else {
                return .failed(Self.goneMessage)
            }
            plan.write(to: ctx.host)
            store.didWriteToPasteboard()            // our own write is not a new copy
            return .dismiss
        })

        if files.count == 1, let path = files.first {
            list.append(Action(id: Self.copyPathID, title: "Copy Path", subtitle: path, icon: .symbol("doc.on.doc"),
                               countsAsPick: copyCountsAsPick) { ctx in
                ctx.host.copyToPasteboard(path)
                store.didWriteToPasteboard()
                return .dismiss
            })
        }

        if item.isPinned {
            list.append(Action(id: Self.pinID, title: "Unpin", subtitle: "Returns it to its place by date",
                               icon: .symbol("pin.slash"), countsAsPick: false) { _ in
                store.setPinned(false, id: key) ? .keepOpen : .failed(Self.goneMessage)
            })
        } else {
            list.append(Action(id: Self.pinID, title: "Pin", subtitle: "Keeps it at the top and never removes it automatically",
                               icon: .symbol("pin"), countsAsPick: false) { _ in
                store.setPinned(true, id: key) ? .keepOpen : .failed(Self.goneMessage)
            })
        }

        list.append(Action(id: Self.deleteID, title: "Delete from Clipboard History", subtitle: "Removes this item; this can’t be undone",
                           icon: .symbol("trash"), isDestructive: true, countsAsPick: false) { _ in
            store.delete(id: key) ? .keepOpen : .failed(Self.goneMessage)
        })
        return list
    }

    // MARK: The commands

    private func showAction() -> Action {
        Action(id: Self.showID, title: ClipboardProvider.Command.show.title, subtitle: "Puts the keyword in the search field",
               icon: .symbol(ClipboardProvider.Command.show.symbol), isDefault: true) { _ in
            .setQuery(ClipboardProvider.keywordQuery)
        }
    }

    private func clearAction() -> Action {
        let store = self.store
        let question = Self.clearQuestion(store: store)
        return Action(id: Self.clearID, title: ClipboardProvider.Command.clear.title,
                      subtitle: "Deletes every item, pinned ones included",
                      icon: .symbol(ClipboardProvider.Command.clear.symbol), isDefault: true, needsConfirmation: true,
                      confirmationMessage: question.message, confirmationDetail: question.detail,
                      confirmationButton: question.button, isDestructive: true, losesData: question.losesData,
                      countsAsPick: false) { _ in
            store.clearAll() ? .dismiss : .failed(Self.clearFailedMessage)
        }
    }

    /// The one question clearing the history asks, from the launcher's command and from the
    /// settings page's button alike: what goes, how much of it, and that it is gone for good.
    static func clearQuestion(store: ClipboardStore) -> SettingsConfirmation {
        let count = store.history?.count ?? 0
        let pinned = store.history?.items.reduce(0) { $0 + ($1.isPinned ? 1 : 0) } ?? 0
        var detail = count == 0 ? "The saved history will be deleted."
            : count == 1 ? "The one item in it will be deleted."
            : "All \(count) items will be deleted."
        if pinned > 0 { detail = String(detail.dropLast()) + ", pinned ones included." }
        detail += " You can’t undo this."
        return SettingsConfirmation(message: "Clear the clipboard history?", detail: detail, button: "Clear History", losesData: true)
    }
}
