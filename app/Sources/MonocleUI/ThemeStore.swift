import AppKit
import MonocleCore

/// Loads theme files: the shipped folder first, then the user's
/// `<storage>/Themes`. A user theme with the same name as a shipped one replaces it.
@MainActor
public final class ThemeStore: ThemeCatalog {
    public static let shippedOrder = ["Claude Dark", "Claude Light", "Claude Code", "System Light", "System Dark", "Monocle"]
    /// The entry that follows the Mac's appearance: System Light by day, System Dark by night,
    /// as the system's own Auto appearance does. It is not a file; `find` resolves it. Offered
    /// when both system themes are there and no theme file took the name for itself.
    public static let automaticName = "System"
    static let automaticLight = "System Light", automaticDark = "System Dark"

    /// Whether the Mac is in Dark appearance right now. The app sets this (it reads
    /// `NSApp.effectiveAppearance`); left alone, "System" is System Light.
    public var systemIsDark: () -> Bool = { false }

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

    /// By name or slug ("Claude Light", "claude-light"). "System" is the system theme for the
    /// Mac's appearance at this moment.
    public func find(_ name: String?) -> Theme? {
        guard let name else { return nil }
        let key = ThemeStore.slug(name)
        if let theme = themes.first(where: { $0.slug == key }) { return theme }
        guard key == ThemeStore.slug(ThemeStore.automaticName), offersAutomatic else { return nil }
        return file(named: systemIsDark() ? ThemeStore.automaticDark : ThemeStore.automaticLight)
    }

    private static func slug(_ name: String) -> String { name.lowercased().replacingOccurrences(of: " ", with: "-") }

    private func file(named name: String) -> Theme? {
        let key = ThemeStore.slug(name)
        return themes.first { $0.slug == key }
    }

    /// Both system themes are installed and no theme file is itself called "System".
    public var offersAutomatic: Bool {
        file(named: ThemeStore.automaticName) == nil && file(named: ThemeStore.automaticLight) != nil
            && file(named: ThemeStore.automaticDark) != nil
    }

    /// Whether a saved theme name means "follow the Mac's appearance".
    public func isAutomatic(_ name: String) -> Bool {
        offersAutomatic && ThemeStore.slug(name) == ThemeStore.slug(ThemeStore.automaticName)
    }

    /// "System" (SPEC 18: follows light and dark and the accent colour), else Claude Dark, else
    /// the first theme there is.
    public var defaultTheme: Theme { find(ThemeStore.automaticName) ?? find("Claude Dark") ?? themes[0] }

    public func theme(named name: String) -> Theme { find(name) ?? defaultTheme }

    // ThemeCatalog
    /// The names a theme pop-up lists: the files' names, with "System" just before System Light.
    public var themeNames: [String] {
        var names = themes.map(\.name)
        if offersAutomatic, let at = names.firstIndex(where: { ThemeStore.slug($0) == ThemeStore.slug(ThemeStore.automaticLight) }) {
            names.insert(ThemeStore.automaticName, at: at)
        }
        return names
    }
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
