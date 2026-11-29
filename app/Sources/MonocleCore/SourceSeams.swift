import Foundation

// Seams between the wave-6 sources (design/WAVE6.md, Stream D) and the modules they meet, which
// they cannot link: projects read the file index's repository flags, shortcuts take Instant
// Send's held files and text.

/// The folders of the file index that hold a git repository (a `.git` folder, or the `.git` file
/// of a worktree or submodule), as the crawler flagged them. Published by MonocleFiles, read by
/// MonocleProjects. Empty while file search is off.
@MainActor
public protocol RepositoryFolderSource: AnyObject {
    /// Absolute paths, as the index spells them. Built from the index when asked: read it when
    /// `onRepositoriesChange` fires, not on a keystroke.
    var repositoryFolders: [String] { get }
    /// Called on the main actor after an applied batch of index changes may have changed
    /// `repositoryFolders` (a repository found or gone, a folder renamed or moved). One listener.
    var onRepositoriesChange: (@MainActor () -> Void)? { get set }
    /// While true, file search leaves out the folder rows of these folders: the projects module
    /// shows each as a project row, and the same folder is not listed twice. Folder listings
    /// (Browse Into) still show them.
    var hidesRepositoryFolderRows: Bool { get set }
    /// The project row that stands for the repository folder at this path, set by MonocleProjects
    /// with `hidesRepositoryFolderRows`. The recent items ask it for a folder that was used as a
    /// folder row ("files:<path>") and is now listed as a project, so one repository is one recent
    /// row. Asked at hide time only.
    var repositoryRow: (@MainActor (String) -> Item?)? { get set }
}

/// What Instant Send holds when Return goes to a row that takes input (SPEC 20).
public enum SubjectInput: Equatable, Sendable {
    case files([URL])
    case text(String)
}

/// Rows that run something with the held input (a shortcut gets the files or the text as its
/// input). Published as a service by the module that issues those rows; MonocleSelection asks it
/// for the send action when the row is no app, folder, engine or Claude row.
@MainActor
public protocol SubjectInputTarget: AnyObject {
    /// The action that runs `row` with `input`, or nil when `row` is not one of this module's.
    func sendAction(_ input: SubjectInput, to row: Item) -> Action?
}
