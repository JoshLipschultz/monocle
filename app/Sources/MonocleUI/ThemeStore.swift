import AppKit
import MonocleCore

/// Loads theme files: the shipped folder first, then the user's
/// `<storage>/Themes`. A user theme with the same name as a shipped one replaces it.
@MainActor
public final class ThemeStore: ThemeCatalog {
    public static let shippedOrder = ["Claude Dark", "Claude Light", "Claude Code", "System Light", "System Dark", "Monocle"]

    public private(set) var themes: [Theme] = []
    public private(set) var reports: [ThemeLoadReport] = []
    public let shippedDirectory: URL?
    public let userDirectory: URL?

    /// - Parameters:
    ///   - shippedDirectory: the folder with the six shipped files (the app bundle's Resources/Themes).
    ///   - userDirectory: `<storage>/Themes`, or nil.
    public init(shippedDirectory: URL?, userDirectory: URL?) {
        self.shippedDirectory = shippedDirectory
        self.userDirectory = userDirectory
        reload()
    }

    public func reload() {
        var byName: [String: Theme] = [:]
        var order: [String] = []
        reports = []
        for dir in [shippedDirectory, userDirectory].compactMap({ $0 }) {
            for (theme, report) in ThemeStore.load(directory: dir) {
                if !report.problems.isEmpty || report.skipped { reports.append(report) }
                guard let theme else { continue }
                if byName[theme.name] == nil { order.append(theme.name) }
                byName[theme.name] = theme
            }
        }
        func rank(_ name: String) -> Int { ThemeStore.shippedOrder.firstIndex(of: name) ?? ThemeStore.shippedOrder.count }
        themes = order.compactMap { byName[$0] }.sorted { (rank($0.name), $0.name) < (rank($1.name), $1.name) }
        if themes.isEmpty {
            Log.line("themes: no theme file could be read; using the built-in theme")
            themes = [Theme.fallback]
        }
        for r in reports {
            for p in r.problems { Log.line("theme \(r.file): \(p)") }
        }
    }

    /// Every *.json in a folder, in file-name order.
    public static func load(directory: URL) -> [(Theme?, ThemeLoadReport)] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        var out: [(Theme?, ThemeLoadReport)] = []
        for f in files.sorted() where f.lowercased().hasSuffix(".json") && !f.hasPrefix(".") {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(f)) else {
                var r = ThemeLoadReport(file: f)
                r.problems = ["could not be read; skipped"]
                r.skipped = true
                out.append((nil, r))
                continue
            }
            let parsed = Theme.parse(data, fileName: f)
            out.append((parsed.theme, parsed.report))
        }
        return out
    }

    /// By name or slug ("Claude Light", "claude-light").
    public func find(_ name: String?) -> Theme? {
        guard let name else { return nil }
        let key = name.lowercased().replacingOccurrences(of: " ", with: "-")
        return themes.first { $0.slug == key }
    }

    public var defaultTheme: Theme { find("Claude Dark") ?? themes[0] }

    public func theme(named name: String) -> Theme { find(name) ?? defaultTheme }

    // ThemeCatalog
    public var themeNames: [String] { themes.map(\.name) }
    public var themeProblems: [String] { reports.flatMap { r in r.problems.map { "\(r.file): \($0)" } } }

    /// Where the shipped themes are: the app bundle's Resources/Themes, else
    /// $MONOCLE_THEMES, else a Themes folder next to or above the executable
    /// (covers running the SwiftPM build straight from the package folder).
    public static func locateShippedDirectory() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL { candidates.append(res.appendingPathComponent("Themes")) }
        if let env = ProcessInfo.processInfo.environment["MONOCLE_THEMES"] { candidates.append(URL(fileURLWithPath: env)) }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Themes"))
            dir = dir.deletingLastPathComponent()
        }
        return candidates.first { url in
            ((try? fm.contentsOfDirectory(atPath: url.path)) ?? []).contains { $0.hasSuffix(".json") }
        }
    }
}
