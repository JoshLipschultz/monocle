import Foundation
import MonocleCore
import SelectionKit

/// Moving and copying files into a folder: the one side effect of Instant Send that `ActionHost`
/// has no call for. The real one (`FileManagerTransfer`) is built only in
/// `InstantSendModule.register(in:)`; tests pass a recording fake.
@MainActor
public protocol FileTransferring: AnyObject, Sendable {
    /// Why the files cannot go into `folder` (a file or the folder gone, a name already taken
    /// there), in a sentence for the panel; nil when they can. Asked before anything is moved, so
    /// a move either starts for every file or for none. A folder into itself or the folder the
    /// items are already in is never offered (`SendTargets.canReceive`, `allAlreadyIn`).
    func problem(moving files: [SubjectFile], into folder: URL) -> String?
    /// Moves or copies the files into the folder. May finish later (a copy to another disk);
    /// failures from then on are logged.
    func transfer(_ files: [SubjectFile], into folder: URL, copy: Bool)
}

/// Folders offered as destinations in a subject's action list (typing "proj" finds "Projects").
/// Any folder the launcher finds is a destination too: Return on a folder row moves or copies there.
@MainActor
public protocol FolderDestinationSource: AnyObject {
    func folders() -> [URL]
}

/// What Instant Send needs from the machine, as one value. `InstantSendModule.register(in:)`
/// builds the real one; tests build one of fakes.
@MainActor
public struct InstantSendEnvironment {
    public var transfer: any FileTransferring
    public var folders: any FolderDestinationSource
    /// The installed Claude app, or nil (a Launch Services lookup in the app).
    public var claudeApplication: @MainActor () -> URL?
    /// The enabled search engines, for "search the web for the selected text".
    public var engines: @MainActor () -> [SearchEngineRow]
    /// Asks for a permission from a deliberate action of the user (Return on the explainer row).
    /// Never called on the hold path.
    public var permissions: any PermissionChecking
    /// The module whose rows run something with the held input (MonocleShortcuts), looked up when
    /// Return goes to such a row; nil when none is registered.
    public var inputTarget: @MainActor () -> (any SubjectInputTarget)?

    public init(transfer: any FileTransferring, folders: any FolderDestinationSource,
                claudeApplication: @escaping @MainActor () -> URL?, engines: @escaping @MainActor () -> [SearchEngineRow],
                permissions: any PermissionChecking, inputTarget: @escaping @MainActor () -> (any SubjectInputTarget)? = { nil }) {
        self.transfer = transfer
        self.folders = folders
        self.claudeApplication = claudeApplication
        self.engines = engines
        self.permissions = permissions
        self.inputTarget = inputTarget
    }
}
