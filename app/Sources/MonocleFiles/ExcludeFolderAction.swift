import Foundation
import MonocleCore

/// "Exclude from Index…" in a folder's or a project's Tab list (SPEC 22): a large repository is
/// the folder most often worth leaving out. Asks first; the question names the
/// folder and says how to take it back. Offered only while file search is on, for a folder
/// inside an indexed folder that no exclusion covers yet. An excluded folder is not in the
/// results, so it never shows this; it is taken back on the Folders page (Remove).
@MainActor
final class ExcludeFolderActions: ActionProvider {
    static let actionID = ActionID(rawValue: "excludeFromIndex")
    static let title = "Exclude from Index…"
    static let subtitle = "Leaves search results · nothing on disk changes"
    static let button = "Exclude"

    static func question(name: String) -> String { "Exclude “\(name)” from the index?" }
    /// `folder` is the folder as the settings will write it ("~/Documents/Taxes/2019"): its
    /// parent tells apart folders that share a name.
    static func detail(name: String, folder: String) -> String {
        let parent = (folder as NSString).deletingLastPathComponent
        let which = parent.isEmpty || parent == folder ? "“\(name)”" : "“\(name)” in \(parent)"
        return "\(which) and everything in it will no longer appear in Monocle’s results. Nothing on disk changes. "
            + "To undo it, remove it from Excluded Folders in Index & Keywords > Folders (⌥⌘I)."
    }

    private weak var provider: FilesProvider?

    init(provider: FilesProvider) { self.provider = provider }

    func actions(for context: ActionContext) -> [Action] {
        guard context.item.kind == .folder || context.item.kind == .project, let url = context.item.payload.fileURL, url.isFileURL,
              let provider, let folder = provider.exclusionCandidate(forFolder: url.path) else { return [] }
        let name = url.lastPathComponent.isEmpty ? folder : url.lastPathComponent
        return [Action(id: Self.actionID, title: Self.title, subtitle: Self.subtitle, icon: .symbol("eye.slash"),
                       needsConfirmation: true, confirmationMessage: Self.question(name: name),
                       confirmationDetail: Self.detail(name: name, folder: folder), confirmationButton: Self.button,
                       countsAsPick: false) { [weak provider] _ in
            guard let provider else { return .failed("File search is not running") }
            // Asked again: the settings may have changed while the question was up.
            guard let folder = provider.exclusionCandidate(forFolder: url.path) else {
                return .failed("“\(name)” is not in the index")
            }
            provider.exclude(folder)
            return .dismiss
        }]
    }
}
