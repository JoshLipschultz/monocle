import AppKit

/// A theme is plain data: colours, font names, radii and row metrics. Files live
/// in proto/Themes/*.json; nothing here is code. A colour is "#RRGGBB" or
/// "#RRGGBBAA" (sRGB), or "system:<name>" for a system colour resolved under the
/// theme's appearance (see ThemeColor.system for the names).
struct Theme: Codable, Sendable {
    struct Window: Codable, Sendable {
        var background: String
        var borderColor: String
        var borderWidth: Double
        var cornerRadius: Double
        var width: Double
        var paddingH: Double
        var paddingV: Double
    }
    struct Search: Codable, Sendable {
        var background: String
        var text: String
        var placeholder: String
        var selection: String
        var caret: String
        var font: String
        var fontSize: Double
        var cornerRadius: Double
        var paddingH: Double
        var paddingV: Double
        /// Gap between the search box and the first row.
        var spacing: Double
    }
    struct TextStyle: Codable, Sendable {
        var font: String
        var size: Double
        var color: String
        var selectedColor: String
    }
    struct Row: Codable, Sendable {
        var height: Double
        var cornerRadius: Double
        var paddingH: Double
        var iconSize: Double
        var iconPadding: Double
        /// Gap between the title and subtitle lines.
        var textSpacing: Double
        var selectedBackground: String
        var iconPlaceholder: String
        var title: TextStyle
        var subtitle: TextStyle
        var shortcut: TextStyle
    }

    var name: String
    /// "light" or "dark": the NSAppearance the panel runs under.
    var appearance: String
    /// nil for an opaque panel; an NSVisualEffectView material name (hudWindow,
    /// popover, menu, sidebar, underWindowBackground, headerView); or "glass" for
    /// Liquid Glass (NSGlassEffectView).
    var material: String?
    var window: Window
    var search: Search
    var row: Row

    var slug: String { name.lowercased().replacingOccurrences(of: " ", with: "-") }
    var isDark: Bool { appearance.lowercased() == "dark" }
    var nsAppearance: NSAppearance { NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance.currentDrawing() }

    static let materialNames = ["hudwindow", "popover", "menu", "sidebar", "underwindowbackground", "headerview", "glass"]

    /// Every colour token in the format, with the path a log line names it by.
    static var colourFields: [(path: String, keyPath: WritableKeyPath<Theme, String>)] { [
        ("window.background", \.window.background), ("window.borderColor", \.window.borderColor),
        ("search.background", \.search.background), ("search.text", \.search.text),
        ("search.placeholder", \.search.placeholder), ("search.selection", \.search.selection),
        ("search.caret", \.search.caret), ("row.selectedBackground", \.row.selectedBackground),
        ("row.iconPlaceholder", \.row.iconPlaceholder),
        ("row.title.color", \.row.title.color), ("row.title.selectedColor", \.row.title.selectedColor),
        ("row.subtitle.color", \.row.subtitle.color), ("row.subtitle.selectedColor", \.row.subtitle.selectedColor),
        ("row.shortcut.color", \.row.shortcut.color), ("row.shortcut.selectedColor", \.row.shortcut.selectedColor),
    ] }
    static var fontFields: [(path: String, keyPath: KeyPath<Theme, String>)] { [
        ("search.font", \.search.font), ("row.title.font", \.row.title.font),
        ("row.subtitle.font", \.row.subtitle.font), ("row.shortcut.font", \.row.shortcut.font),
    ] }

    /// Replaces values the panel cannot use with the fallback theme's and returns
    /// one line per problem, so a bad file is reported instead of drawn in magenta.
    mutating func repair(fallback: Theme) -> [String] {
        var problems: [String] = []
        if !["light", "dark"].contains(appearance.lowercased()) {
            problems.append("appearance \"\(appearance)\" is not light or dark; using dark")
            appearance = "dark"
        }
        if let m = material, !Theme.materialNames.contains(m.lowercased()) {
            problems.append("unknown material \"\(m)\"; using popover (known: \(Theme.materialNames.joined(separator: ", ")))")
            material = "popover"
        }
        let look = nsAppearance
        for field in Theme.colourFields where ThemeColor.resolve(self[keyPath: field.keyPath], appearance: look) == nil {
            problems.append("bad colour \"\(self[keyPath: field.keyPath])\" at \(field.path); using the fallback theme's \(fallback[keyPath: field.keyPath])")
            self[keyPath: field.keyPath] = fallback[keyPath: field.keyPath]
        }
        for field in Theme.fontFields where !fontResolves(self[keyPath: field.keyPath]) {
            problems.append("font \"\(self[keyPath: field.keyPath])\" at \(field.path) was not found; using the system font")
        }
        return problems
    }
}

// MARK: - Colour maths

struct RGBA: Sendable {
    var r, g, b, a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    /// "#RRGGBB" or "#RRGGBBAA".
    init?(hex: String) {
        var s = Substring(hex)
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let rgba = s.count == 6 ? (v << 8) | 0xFF : v
        r = Double((rgba >> 24) & 0xFF) / 255
        g = Double((rgba >> 16) & 0xFF) / 255
        b = Double((rgba >> 8) & 0xFF) / 255
        a = Double(rgba & 0xFF) / 255
    }

    /// Source-over compositing onto an opaque backdrop.
    func over(_ bg: RGBA) -> RGBA {
        RGBA(r: r * a + bg.r * (1 - a), g: g * a + bg.g * (1 - a), b: b * a + bg.b * (1 - a), a: 1)
    }

    /// WCAG 2.x relative luminance (alpha ignored; composite first).
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    static func contrast(_ x: RGBA, _ y: RGBA) -> Double {
        let a = x.luminance, b = y.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var cgColor: CGColor { nsColor.cgColor }
}

/// Colour tokens: hex, or a system colour by name.
enum ThemeColor {
    static let systemPrefix = "system:"

    static func isSystem(_ token: String) -> Bool { token.lowercased().hasPrefix(systemPrefix) }

    /// The system colours a theme may name, e.g. "system:controlAccentColor".
    static func system(_ name: String) -> NSColor? {
        switch name.lowercased() {
        case "labelcolor": return .labelColor
        case "secondarylabelcolor": return .secondaryLabelColor
        case "tertiarylabelcolor": return .tertiaryLabelColor
        case "textcolor": return .textColor
        case "placeholdertextcolor": return .placeholderTextColor
        case "controlaccentcolor": return .controlAccentColor
        case "selectedcontentbackgroundcolor": return .selectedContentBackgroundColor
        case "alternateselectedcontroltextcolor": return .alternateSelectedControlTextColor
        case "selectedtextbackgroundcolor": return .selectedTextBackgroundColor
        case "selectedtextcolor": return .selectedTextColor
        case "separatorcolor": return .separatorColor
        case "windowbackgroundcolor": return .windowBackgroundColor
        default: return nil
        }
    }

    /// nil when the token is neither a hex colour nor a known system colour.
    /// System colours are resolved under `appearance` (the panel's, not the app's)
    /// to fixed sRGB components, so layers, Core Text and the contrast maths all
    /// see the same value. They follow the user's accent and contrast settings.
    static func resolve(_ token: String, appearance: NSAppearance) -> RGBA? {
        guard isSystem(token) else { return RGBA(hex: token) }
        guard let dynamic = system(String(token.dropFirst(systemPrefix.count))) else { return nil }
        var out: RGBA?
        appearance.performAsCurrentDrawingAppearance {
            if let c = dynamic.usingColorSpace(.sRGB) {
                out = RGBA(r: c.redComponent, g: c.greenComponent, b: c.blueComponent, a: c.alphaComponent)
            }
        }
        return out
    }
}

struct ContrastPair {
    var pair: String
    var ratio: Double
    /// 4.5 for text (WCAG 1.4.3), 3 for the caret and the selection fill (WCAG 1.4.11).
    var required: Double
    /// Text pairs fail the snapshot run; the 3:1 pairs are reported only.
    var gating: Bool
    /// True when a system colour is involved, so the ratio follows the user's settings.
    var dependsOnSystemColours: Bool
    var passes: Bool { ratio >= required }
}

extension Theme {
    private func c(_ token: String) -> RGBA {
        ThemeColor.resolve(token, appearance: nsAppearance) ?? RGBA(r: 1, g: 0, b: 1)
    }

    /// What the window colour sits on. For material themes the real backdrop is
    /// whatever is behind the panel after the system blur; this nominal grey is
    /// only a stand-in for contrast maths and snapshots.
    var nominalBackdrop: RGBA {
        material == nil ? RGBA(r: 0, g: 0, b: 0)
            : (isDark ? RGBA(r: 0.125, g: 0.125, b: 0.125) : RGBA(r: 0.91, g: 0.91, b: 0.91))
    }

    /// WCAG contrast ratios for every text/background pair the panel draws, plus
    /// the two non-text pairs that carry state (caret, selected-row fill).
    func contrastReport() -> [ContrastPair] {
        let base = c(window.background).over(nominalBackdrop)
        let searchBG = c(search.background).over(base)
        let selBG = c(row.selectedBackground).over(base)
        let highlight = c(search.selection).over(searchBG)
        var out: [ContrastPair] = []
        func add(_ pair: String, _ fg: String, on bg: RGBA, _ required: Double, _ gating: Bool, _ involved: [String]) {
            out.append(ContrastPair(pair: pair, ratio: RGBA.contrast(c(fg).over(bg), bg), required: required, gating: gating,
                                    dependsOnSystemColours: involved.contains(where: ThemeColor.isSystem)))
        }
        let win = [window.background]
        add("search text / search box", search.text, on: searchBG, 4.5, true, win + [search.text, search.background])
        add("placeholder / search box", search.placeholder, on: searchBG, 4.5, true, win + [search.placeholder, search.background])
        add("search text / text selection", search.text, on: highlight, 4.5, true,
            win + [search.text, search.background, search.selection])
        for (label, st) in [("title", row.title), ("subtitle", row.subtitle), ("shortcut", row.shortcut)] {
            add("\(label) / window", st.color, on: base, 4.5, true, win + [st.color])
            add("\(label) selected / selected row", st.selectedColor, on: selBG, 4.5, true,
                win + [st.selectedColor, row.selectedBackground])
        }
        add("caret / search box (3:1)", search.caret, on: searchBG, 3, false, win + [search.caret, search.background])
        out.append(ContrastPair(pair: "selected row fill / window (3:1)", ratio: RGBA.contrast(selBG, base), required: 3,
                                gating: false, dependsOnSystemColours: (win + [row.selectedBackground]).contains(where: ThemeColor.isSystem)))
        return out
    }
}

// MARK: - Resolved style

func resolveFont(_ name: String, size: CGFloat) -> NSFont {
    lookUpFont(name, size: size) ?? .systemFont(ofSize: size)
}

func fontResolves(_ name: String) -> Bool { lookUpFont(name, size: 12) != nil }

/// "System" plus optional weight/design words, a PostScript name, or a family name.
private func lookUpFont(_ name: String, size: CGFloat) -> NSFont? {
    let lower = name.lowercased()
    if lower == "system" || lower.hasPrefix("system ") {
        var weight = NSFont.Weight.regular
        var design: NSFontDescriptor.SystemDesign?
        for part in lower.split(separator: " ").dropFirst() {
            switch part {
            case "thin": weight = .thin
            case "light": weight = .light
            case "medium": weight = .medium
            case "semibold": weight = .semibold
            case "bold": weight = .bold
            case "rounded": design = .rounded
            case "mono": design = .monospaced
            case "serif": design = .serif
            default: return nil
            }
        }
        let base = NSFont.systemFont(ofSize: size, weight: weight)
        if let design, let d = base.fontDescriptor.withDesign(design), let f = NSFont(descriptor: d, size: size) {
            return f
        }
        return base
    }
    if let f = NSFont(name: name, size: size) { return f }
    return NSFontManager.shared.font(withFamily: name, traits: [], weight: 5, size: size)
}

/// A theme resolved to AppKit objects. Built once per theme switch, read by all three lists.
struct ThemeStyle {
    struct Text {
        var font: NSFont
        var color: NSColor
        var selectedColor: NSColor
        var lineHeight: CGFloat
    }

    /// What is behind the tint layer.
    enum Backdrop: Equatable {
        case opaque
        case material(NSVisualEffectView.Material)
        case glass
    }

    let theme: Theme
    let appearance: NSAppearance
    let windowBackground: NSColor
    let border: NSColor
    let searchBackground: NSColor
    let searchText: NSColor
    let placeholder: NSColor
    let selection: NSColor
    let caret: NSColor
    let searchFont: NSFont
    let selectedRow: NSColor
    let title: Text
    let subtitle: Text
    let shortcut: Text
    /// Shown in a row until the app's icon bitmap is ready.
    let iconPlaceholder: CGImage?
    let backdrop: Backdrop

    init(_ t: Theme) {
        theme = t
        let look = t.nsAppearance
        // Themes are repaired at load, so the magenta only shows for a theme built in code.
        func color(_ token: String) -> NSColor {
            (ThemeColor.resolve(token, appearance: look) ?? RGBA(r: 1, g: 0, b: 1)).nsColor
        }
        func text(_ s: Theme.TextStyle) -> Text {
            let f = resolveFont(s.font, size: s.size)
            return Text(font: f, color: color(s.color), selectedColor: color(s.selectedColor),
                        lineHeight: ceil(f.ascender - f.descender + f.leading))
        }
        appearance = look
        windowBackground = color(t.window.background)
        border = color(t.window.borderColor)
        searchBackground = color(t.search.background)
        searchText = color(t.search.text)
        placeholder = color(t.search.placeholder)
        selection = color(t.search.selection)
        caret = color(t.search.caret)
        searchFont = resolveFont(t.search.font, size: t.search.fontSize)
        selectedRow = color(t.row.selectedBackground)
        title = text(t.row.title)
        subtitle = text(t.row.subtitle)
        shortcut = text(t.row.shortcut)
        iconPlaceholder = ThemeStyle.makePlaceholder(color: color(t.row.iconPlaceholder).cgColor)
        switch t.material?.lowercased() {
        case nil: backdrop = .opaque
        case "glass": backdrop = .glass
        case "menu": backdrop = .material(.menu)
        case "sidebar": backdrop = .material(.sidebar)
        case "underwindowbackground": backdrop = .material(.underWindowBackground)
        case "headerview": backdrop = .material(.headerView)
        case "hudwindow": backdrop = .material(.hudWindow)
        default: backdrop = .material(.popover)
        }
    }

    private static func makePlaceholder(color: CGColor) -> CGImage? {
        let px = 64
        guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let r = CGRect(x: 6, y: 6, width: px - 12, height: px - 12)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(color)
        ctx.fillPath()
        return ctx.makeImage()
    }
}

/// Row geometry shared by the three list implementations, so they draw the same
/// thing. Rects are row-local with y growing downward.
struct RowLayout: Equatable {
    var width: CGFloat
    var height: CGFloat
    var cornerRadius: CGFloat
    var icon: CGRect
    var title: CGRect
    var subtitle: CGRect
    var hint: CGRect
    /// Text baselines, row-local with y down, on a whole device pixel. All three
    /// lists place their text on these instead of centring it their own way.
    var titleBaseline: CGFloat = 0
    var subtitleBaseline: CGFloat = 0
    var hintBaseline: CGFloat = 0

    init(style: ThemeStyle, width: CGFloat, scale: CGFloat) {
        let r = style.theme.row
        self.width = width
        height = r.height
        cornerRadius = r.cornerRadius
        icon = CGRect(x: r.paddingH, y: ((r.height - r.iconSize) / 2).rounded(), width: r.iconSize, height: r.iconSize)
        let hintWidth = ceil(("\u{2318}0" as NSString).size(withAttributes: [.font: style.shortcut.font]).width) + 4
        hint = CGRect(x: width - r.paddingH - 4 - hintWidth,
                      y: ((r.height - style.shortcut.lineHeight) / 2).rounded(),
                      width: hintWidth, height: style.shortcut.lineHeight)
        let textX = icon.maxX + r.iconPadding
        let block = style.title.lineHeight + r.textSpacing + style.subtitle.lineHeight
        let top = ((r.height - block) / 2).rounded()
        let textWidth = max(10, hint.minX - 12 - textX)
        title = CGRect(x: textX, y: top, width: textWidth, height: style.title.lineHeight)
        subtitle = CGRect(x: textX, y: top + style.title.lineHeight + r.textSpacing,
                          width: textWidth, height: style.subtitle.lineHeight)
        // The font's ascent + descent centred in its line box.
        func baseline(_ t: ThemeStyle.Text, _ rect: CGRect) -> CGFloat {
            let ascent = t.font.ascender, descent = -t.font.descender
            let y = rect.minY + (rect.height - (ascent + descent)) / 2 + ascent
            return (y * scale).rounded() / scale
        }
        titleBaseline = baseline(style.title, title)
        subtitleBaseline = baseline(style.subtitle, subtitle)
        hintBaseline = baseline(style.shortcut, hint)
    }
}

// MARK: - Loading

struct ThemeStore {
    static let shippedOrder = ["Claude Dark", "Claude Light", "Claude Code", "System Light", "System Dark", "Monocle"]
    private(set) var themes: [Theme] = []
    private(set) var directory: String?

    /// Search order: --themes-dir, $MONOCLE_THEMES, then a Themes folder next to
    /// or above the executable (covers .build/release inside proto/), then ./Themes.
    init(explicitDir: String?) {
        var candidates: [String] = []
        if let explicitDir { candidates.append(explicitDir) }
        if let env = ProcessInfo.processInfo.environment["MONOCLE_THEMES"] { candidates.append(env) }
        var dir = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
        for _ in 0..<6 {
            candidates.append(dir.appendingPathComponent("Themes").path)
            dir = dir.deletingLastPathComponent()
        }
        candidates.append(FileManager.default.currentDirectoryPath + "/Themes")
        for c in candidates {
            let loaded = ThemeStore.load(dir: c)
            if !loaded.isEmpty {
                themes = loaded
                directory = c
                break
            }
        }
        if themes.isEmpty {
            logLine("no theme files found; using the built-in fallback theme")
            themes = [ThemeStore.fallback]
        }
    }

    private static func load(dir: String) -> [Theme] {
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        let defaults = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(fallback))) as? [String: Any] ?? [:]
        var out: [Theme] = []
        for f in files.sorted() where f.hasSuffix(".json") {
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: dir + "/" + f))
                guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    logLine("theme \(f) skipped: the top level is not an object")
                    continue
                }
                if object["name"] == nil { object["name"] = String(f.dropLast(5)) }
                // A key this build knows and the file lacks takes the fallback theme's
                // value, so a file written for an older format keeps loading.
                var missing: [String] = []
                let merged = fillMissing(object, from: defaults, path: "", missing: &missing)
                var theme = try JSONDecoder().decode(Theme.self, from: JSONSerialization.data(withJSONObject: merged))
                if !missing.isEmpty {
                    logLine("theme \(f): missing \(missing.joined(separator: ", ")); filled from the built-in fallback theme")
                }
                for problem in theme.repair(fallback: fallback) { logLine("theme \(f): \(problem)") }
                out.append(theme)
            } catch {
                logLine("theme \(f) skipped: \(error)")
            }
        }
        func rank(_ t: Theme) -> Int { shippedOrder.firstIndex(of: t.name) ?? shippedOrder.count }
        return out.sorted { (rank($0), $0.name) < (rank($1), $1.name) }
    }

    private static func fillMissing(_ object: [String: Any], from defaults: [String: Any], path: String,
                                    missing: inout [String]) -> [String: Any] {
        var out = object
        for (key, value) in defaults {
            let here = path.isEmpty ? key : path + "." + key
            if let mine = object[key] {
                if let mineDict = mine as? [String: Any], let defaultDict = value as? [String: Any] {
                    out[key] = fillMissing(mineDict, from: defaultDict, path: here, missing: &missing)
                }
            } else {
                out[key] = value
                missing.append(here)
            }
        }
        return out
    }

    func find(_ name: String?) -> Theme? {
        guard let name else { return nil }
        let key = name.lowercased().replacingOccurrences(of: " ", with: "-")
        return themes.first { $0.slug == key }
    }

    var defaultTheme: Theme { find("Claude Dark") ?? themes[0] }

    static let fallback = Theme(
        name: "Fallback", appearance: "dark", material: nil,
        window: .init(background: "#262624FF", borderColor: "#00000000", borderWidth: 0, cornerRadius: 16,
                      width: 700, paddingH: 10, paddingV: 10),
        search: .init(background: "#30302EFF", text: "#FAF9F5FF", placeholder: "#B0AEA5FF", selection: "#D9775766",
                      caret: "#D97757FF", font: "System Light", fontSize: 28, cornerRadius: 10,
                      paddingH: 12, paddingV: 8, spacing: 8),
        row: .init(height: 52, cornerRadius: 10, paddingH: 8, iconSize: 40, iconPadding: 10, textSpacing: 1,
                   selectedBackground: "#D97757FF", iconPlaceholder: "#FAF9F51F",
                   title: .init(font: "System", size: 18, color: "#F0EEE6FF", selectedColor: "#141413FF"),
                   subtitle: .init(font: "System", size: 12, color: "#B0AEA5FF", selectedColor: "#141413E0"),
                   shortcut: .init(font: "System", size: 14, color: "#D97757FF", selectedColor: "#141413FF")))
}
