import Foundation

/// One folder of `Settings.exclusions.excludedFolders` as the index sees it (SPEC 22).
public struct ExcludedFolderStatus: Sendable, Equatable {
    /// The folder exactly as it is written in the settings ("~/Documents/Old Projects"), so the
    /// Folders page can join the two lists by string equality.
    public var path: String
    /// The files and folders it took out of the index when it took effect, the folder itself
    /// included, taken from the index's own list at that moment (nothing inside an excluded
    /// folder is ever read to count it). nil when that is not known: while file search is off,
    /// for a folder outside every indexed folder, for one the index did not hold then, and
    /// while a first count is still being made (`isCounting`).
    public var hiddenCount: Int?
    /// The folder is not inside any indexed folder (and holds none), so it hides nothing now.
    /// It is kept: it takes effect if a folder that contains it is added.
    public var isOutsideIndexedFolders: Bool
    /// Why it hides nothing, when there is a reason other than being outside ("Folder not found").
    public var problem: String?
    /// It lies inside an indexed folder that is itself excluded, so it hides nothing more.
    /// `problem` then says so in words; this is what code branches on.
    public var isInsideExcludedFolder: Bool
    /// The count is being made off the main thread from the index's list as it was when the
    /// exclusion took effect; `onChange` announces it when it is done. The page shows a
    /// placeholder meanwhile, and the count it replaces (if any) is `hiddenCount`.
    public var isCounting: Bool

    public init(path: String, hiddenCount: Int? = nil, isOutsideIndexedFolders: Bool = false, problem: String? = nil,
                isInsideExcludedFolder: Bool = false, isCounting: Bool = false) {
        self.isInsideExcludedFolder = isInsideExcludedFolder
        self.isCounting = isCounting
        self.path = path
        self.hiddenCount = hiddenCount
        self.isOutsideIndexedFolders = isOutsideIndexedFolders
        self.problem = problem
    }
}

/// The excluded folders for the Folders page. Provided by MonocleFiles alongside
/// `IndexStatusSource` (the same object); changes are announced through that protocol's
/// `onChange`. Excluding and un-excluding is a change of `Settings.exclusions.excludedFolders`
/// through the `SettingsStore`: the index follows the store and rescans the affected folders.
@MainActor
public protocol ExcludedFolderSource: AnyObject {
    /// One entry per folder of `Settings.exclusions.excludedFolders`, in that order. Empty while
    /// file search is off.
    var excludedFolders: [ExcludedFolderStatus] { get }
}
