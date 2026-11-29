import Foundation
import MonocleCore

/// What Return on a project row opens it in ("Open projects in").
enum ProjectOpener: String, CaseIterable, Codable, Sendable {
    case claudeCode, xcode, vsCode, zed, finder

    var title: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .xcode: return "Xcode"
        case .vsCode: return "VS Code"
        case .zed: return "Zed"
        case .finder: return "Finder"
        }
    }

    /// The application's bundle identifier; nil for Finder (the folder is simply opened).
    var bundleIdentifier: String? {
        switch self {
        case .claudeCode: return ProjectApps.claude
        case .xcode: return ProjectApps.xcode
        case .vsCode: return ProjectApps.vsCode
        case .zed: return ProjectApps.zed
        case .finder: return nil
        }
    }
}

/// Bundle identifiers of the applications a project opens in.
enum ProjectApps {
    static let claude = "com.anthropic.claudefordesktop"
    static let xcode = "com.apple.dt.Xcode"
    static let vsCode = "com.microsoft.VSCode"
    static let zed = "dev.zed.Zed"
    static let defaultTerminal = "/System/Applications/Utilities/Terminal.app"
}

/// The module's settings, in `Settings.modules["Projects"]`. Decoding is tolerant: a missing or
/// malformed key takes its default.
struct ProjectsOptions: Codable, Equatable, Sendable {
    /// Folders looked in for repositories (two levels deep), "~" allowed. These are found even
    /// with file search off; repositories inside the indexed folders are found by the index.
    static let defaultFolders = ["~/Developer", "~/dev", "~/Projects", "~/src", "~/code"]

    /// nil: Claude Code when Claude is installed, otherwise Finder.
    var openIn: ProjectOpener?
    var folders: [String] = ProjectsOptions.defaultFolders

    init(openIn: ProjectOpener? = nil, folders: [String] = ProjectsOptions.defaultFolders) {
        self.openIn = openIn
        self.folders = folders
    }

    private enum CodingKeys: String, CodingKey { case openIn, folders }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        openIn = (try? c.decode(String.self, forKey: .openIn)).flatMap(ProjectOpener.init(rawValue:))
        if let v = try? c.decode([String].self, forKey: .folders) { folders = v }
    }

    static func read(_ settings: Settings) -> ProjectsOptions {
        settings.moduleSettings(ProjectsModule.moduleName, as: ProjectsOptions.self) ?? ProjectsOptions()
    }

    /// The opener Return uses, given whether Claude is installed.
    func opener(claudeInstalled: Bool) -> ProjectOpener {
        openIn ?? (claudeInstalled ? .claudeCode : .finder)
    }

    /// The project folders as absolute paths, empty entries dropped.
    func expandedFolders(home: String) -> [String] {
        folders.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { folder in
            if folder == "~" { return home }
            if folder.hasPrefix("~/") { return home + folder.dropFirst() }
            return folder
        }
    }
}
