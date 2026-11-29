import AppKit
import HandoffKit
import MonocleCore
import SelectionKit
import SelectionKitSystem

// The only file that builds the real pieces: SelectionKitSystem's readers (Finder through an
// Apple Event, selected text through Accessibility), the NSWorkspace frontmost app, the
// permission prompts, Launch Services lookups and FileManager moves. Nothing here runs in a test:
// `InstantSendModule.register(in:environment:)` and `InstantSendController.init` take fakes.

/// The real environment and controller.
@MainActor
public enum InstantSendSystem {
    static func environment(registrar: ModuleRegistrar) -> InstantSendEnvironment {
        InstantSendEnvironment(
            transfer: FileManagerTransfer(),
            folders: IndexedFolderDestinations(registrar: registrar),
            claudeApplication: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: HandoffApp.claude.bundleIdentifier) },
            engines: { registrar.service(SearchEngineSettingsSource.self)?.engines ?? [] },
            permissions: SystemPermissions(),
            // Looked up when used: MonocleCalc and MonocleAI register after Instant Send.
            calculate: { [weak registrar] text in registrar?.service(CalcService.self)?.answer(forHeldText: text) },
            templateActions: { [weak registrar] held in registrar?.service(PromptTemplateSource.self)?.templateActions(for: held) ?? [] })
    }

    /// The controller over the real readers. The coordinator and the detector both use the
    /// system uptime clock, the timebase of the hot key events' stamps.
    public static func controller(send: InstantSend, panel: any InstantSendPanel,
                                  readsText: @escaping @MainActor () -> Bool) -> InstantSendController {
        InstantSendController(coordinator: SelectionCoordinator.system(), frontmost: WorkspaceFrontmostAppReader(), panel: panel,
                              session: send.session, notices: send.notices, readsText: readsText,
                              isDirectory: { url in
                                  // A folder as Finder shows it: a directory that is not a package.
                                  let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                                  return v?.isDirectory == true && v?.isPackage != true
                              })
    }
}

/// Moves and copies with FileManager. Never replaces anything: a name already taken in the folder
/// is refused before any file moves. The work runs on a utility queue (a copy to another disk
/// can take a while); a failure from there on is written to the log.
@MainActor
final class FileManagerTransfer: FileTransferring {
    private static let queue = DispatchQueue(label: "app.monocle.instant-send.transfer", qos: .userInitiated)

    func problem(moving files: [SubjectFile], into folder: URL) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
            return "\u{201C}\(folder.lastPathComponent)\u{201D} is not there any more"
        }
        var names = Set<String>()
        for f in files {
            guard fm.fileExists(atPath: f.url.path) else { return "\u{201C}\(f.name)\u{201D} is not there any more" }
            let target = folder.appendingPathComponent(f.name)
            if fm.fileExists(atPath: target.path) || !names.insert(f.name).inserted {
                return "\u{201C}\(folder.lastPathComponent)\u{201D} already has an item named \u{201C}\(f.name)\u{201D}"
            }
        }
        return nil
    }

    func transfer(_ files: [SubjectFile], into folder: URL, copy: Bool) {
        let urls = files.map(\.url)
        Self.queue.async {
            let fm = FileManager.default
            for url in urls {
                let target = folder.appendingPathComponent(url.lastPathComponent)
                do {
                    if copy { try fm.copyItem(at: url, to: target) } else { try fm.moveItem(at: url, to: target) }
                } catch {
                    let code = (error as NSError).code
                    Log.line("instant send: \(copy ? "copy" : "move") of one item failed (Cocoa error \(code))")
                }
            }
        }
    }
}

/// The folders file search indexes, and the folders directly inside them, as destinations. Only
/// while file search is on: while it is off Monocle reads none of these folders (and macOS is not
/// asked for them on Instant Send's account). Listed when a subject's action list is first
/// built, once per subject.
@MainActor
final class IndexedFolderDestinations: FolderDestinationSource {
    private weak var registrar: ModuleRegistrar?
    static let limit = 200

    init(registrar: ModuleRegistrar) { self.registrar = registrar }

    func folders() -> [URL] {
        guard let registrar, let index = registrar.service(IndexStatusSource.self), index.isEnabled else { return [] }
        let roots = registrar.settings.settings.expandedIndexedFolders().map { URL(fileURLWithPath: $0, isDirectory: true) }
        let fm = FileManager.default
        var out: [URL] = []
        for root in roots {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else { continue }
            out.append(root)
            let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isPackageKey],
                                                        options: [.skipsHiddenFiles])) ?? []
            let folders = children.filter { url in
                let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                return v?.isDirectory == true && v?.isPackage != true
            }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            out += folders
            if out.count >= Self.limit { break }
        }
        return Array(out.prefix(Self.limit))
    }
}
