import Foundation
import FileIndexKit
import MonocleCore

/// The module's own settings, `Settings.modules["Files"]`. The folders and the exclusion rules
/// are the app's (`Settings.indexedFolders`, `Settings.exclusions`): the Index tab edits them.
struct FilesOptions: Codable, Equatable {
    /// The master switch. Off until the user turns it on: Monocle reads none of the indexed
    /// folders before that, so macOS asks for access at that moment and not at first launch.
    var enabled = false

    init(enabled: Bool = false) { self.enabled = enabled }

    private enum CodingKeys: String, CodingKey { case enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? false
    }

    static func read(_ settings: Settings) -> FilesOptions {
        settings.moduleSettings(FilesModule.moduleName, as: FilesOptions.self) ?? FilesOptions()
    }
}

/// From the app's settings to the kit's configuration.
enum FilesRules {
    /// The kit's standard rules with the user's choices laid over them.
    ///
    /// Folder names: the kit skips more names than the app's settings list by default. A name
    /// in the user's list is skipped; a name of the app's default list that the user took out
    /// is not; the kit's other defaults (`dist`, `venv`, `site-packages`, …) stay skipped.
    static func kitRules(from rules: MonocleCore.ExclusionRules) -> FileIndexKit.ExclusionRules {
        var out = FileIndexKit.ExclusionRules.standard
        out.skipHidden = rules.hiddenFiles
        out.packagesAsLeaves = rules.packageContents
        out.honorBundleBit = rules.packageContents
        let listed = Set(rules.folderNames.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        let takenOut = Set(MonocleCore.ExclusionRules().folderNames).subtracting(listed)
        out.skippedDirectoryNames = out.skippedDirectoryNames.subtracting(takenOut).union(listed)
        out.globPatterns = rules.patterns.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return out
    }

    static func expand(_ folder: String, home: String) -> String {
        folder == "~" ? home : folder.hasPrefix("~/") ? home + folder.dropFirst(1) : folder
    }

    static func configuration(for settings: Settings, home: String) -> IndexConfiguration {
        IndexConfiguration(roots: settings.indexedFolders.map { RootConfiguration(path: expand($0, home: home)) },
                           rules: kitRules(from: settings.exclusions))
    }
}

/// Wording, in one place.
enum FilesText {
    // What is wrong with a folder, as the Index tab shows it in the folder's row.
    static let missing = "Folder not found"
    static let incomplete = "Scan incomplete"
    static let unreadable = "Could not be read"
    static let invalidPath = "Not a full path"
    static let duplicate = "Listed twice"

    /// A folder path as a subtitle shows it: the home folder as "~".
    static func abbreviate(_ path: String, homes: [String]) -> String {
        for home in homes where !home.isEmpty && home != "/" {
            if path == home { return "~" }
            if path.hasPrefix(home), path.utf8.count > home.utf8.count,
               path.utf8[path.utf8.index(path.utf8.startIndex, offsetBy: home.utf8.count)] == UInt8(ascii: "/") {
                return "~" + path.dropFirst(home.count)
            }
        }
        return path
    }

    /// A file or folder row's subtitle (SPEC 19): the name of the folder it is in, not its path.
    /// Strings only, so nothing is read per keystroke; the root of the disk reads as "/".
    static func parentName(_ folder: String) -> String {
        var trimmed = Substring(folder)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        guard let slash = trimmed.lastIndex(of: "/"), trimmed.index(after: slash) < trimmed.endIndex else {
            return String(trimmed)
        }
        return String(trimmed[trimmed.index(after: slash)...])
    }

    static func count(_ n: Int, locale: Locale) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = locale
        return (f.string(from: NSNumber(value: n)) ?? "\(n)") + (n == 1 ? " item" : " items")
    }

    static func folders(_ n: Int) -> String { "\(n) folder\(n == 1 ? "" : "s")" }
}
