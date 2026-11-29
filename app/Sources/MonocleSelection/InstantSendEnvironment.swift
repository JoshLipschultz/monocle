import Foundation
import MonocleCore
import SelectionKit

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
    /// Moving, copying and making aliases into a folder (`FileFiling`, through the action host).
    public var filing: FileFiling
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
    /// The calculator's answer for held text (MonocleCalc's `CalcService`), asked once per hold.
    public var calculate: @MainActor (String) -> CalcAnswer?
    /// The prompt templates for the held subject's Tab list (MonocleAI's `PromptTemplateSource`).
    public var templateActions: @MainActor (HeldSubject) -> [Action]

    public init(filing: FileFiling = FileFiling(index: { nil }), folders: any FolderDestinationSource,
                claudeApplication: @escaping @MainActor () -> URL?, engines: @escaping @MainActor () -> [SearchEngineRow],
                permissions: any PermissionChecking,
                inputTarget: @escaping @MainActor () -> (any SubjectInputTarget)? = { nil },
                calculate: @escaping @MainActor (String) -> CalcAnswer? = { _ in nil },
                templateActions: @escaping @MainActor (HeldSubject) -> [Action] = { _ in [] }) {
        self.filing = filing
        self.folders = folders
        self.claudeApplication = claudeApplication
        self.engines = engines
        self.permissions = permissions
        self.inputTarget = inputTarget
        self.calculate = calculate
        self.templateActions = templateActions
    }
}
