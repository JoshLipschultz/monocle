import AppKit
import MonocleCore

/// A theme is plain data: colours, font names, radii and row metrics. The six
/// shipped ones are JSON files in Themes/; users add their own under
/// `<storage>/Themes/`.
///
/// - A colour is "#RRGGBB" or "#RRGGBBAA" (sRGB), or "system:<name>" for a
///   system colour resolved under the theme's appearance (see `ThemeColor.system`).
/// - A font is a family or PostScript name, or "System" followed by any of
///   Thin, Light, Medium, Semibold, Bold, Rounded, Mono, Serif.
/// - `material` is absent for an opaque panel, an NSVisualEffectView material
///   (popover, menu, sidebar, hudWindow, underWindowBackground, headerView), or
///   "glass" for Liquid Glass.
///
/// Reading is tolerant (`Theme.parse`): a key the file lacks takes the built-in
/// default, a bad value is replaced and reported, an unknown key is ignored. So
/// adding a token to this struct never breaks a file written before it existed.
public struct Theme: Codable, Sendable, Equatable {
    public struct Window: Codable, Sendable, Equatable {
        public var background: String
        public var borderColor: String
        public var borderWidth: Double
        public var cornerRadius: Double
        public var width: Double
        public var paddingH: Double
        public var paddingV: Double
    }
    public struct Search: Codable, Sendable, Equatable {
        public var background: String
        public var text: String
        public var placeholder: String
        public var selection: String
        public var caret: String
        public var font: String
        public var fontSize: Double
        public var cornerRadius: Double
        public var paddingH: Double
        public var paddingV: Double
        /// Gap between the search box and the first row.
        public var spacing: Double
    }
    public struct TextStyle: Codable, Sendable, Equatable {
        public var font: String
        public var size: Double
        public var color: String
        public var selectedColor: String
    }
    public struct Row: Codable, Sendable, Equatable {
        public var height: Double
        public var cornerRadius: Double
        public var paddingH: Double
        public var iconSize: Double
        public var iconPadding: Double
        /// Gap between the title and subtitle lines.
        public var textSpacing: Double
        public var selectedBackground: String
        public var iconPlaceholder: String
        public var title: TextStyle
        public var subtitle: TextStyle
        public var shortcut: TextStyle
    }
    /// The position indicator shown when there are more results than visible rows, the thin
    /// separators between rows, and whether the Command-digit hints are drawn (SPEC 19: off).
    public struct List: Codable, Sendable, Equatable {
        public var indicatorColor: String
        public var indicatorWidth: Double
        /// The 0.5 pt lines between rows and under the header (SPEC 19).
        public var separatorColor: String
        /// Draw "⌘1" … "⌘9" (and "Tab ⇥", "↩") at the right of the rows. Off by default: the
        /// chords work either way (SPEC 19).
        public var showsShortcuts: Bool
    }
    /// The LaunchBar-style header (SPEC 19): the selected item's large icon and name, with the
    /// typed text right-aligned in small capitals. In the text modes the band holds the field
    /// instead, in `search.font` at `search.fontSize`, so the list never moves.
    public struct Header: Codable, Sendable, Equatable {
        /// The band's height; the field box fills it in the text modes.
        public var height: Double
        public var iconSize: Double
        /// The item's name ("Chess").
        public var font: String
        /// The placeholder name ("Monocle", "No Results").
        public var placeholderFont: String
        public var size: Double
        /// The typed text, in small capitals.
        public var typedSize: Double
    }

    public var name: String
    /// "light" or "dark": the NSAppearance the panel runs under.
    public var appearance: String
    public var material: String?
    public var window: Window
    public var search: Search
    public var row: Row
    public var list: List
    public var header: Header

    public var slug: String { name.lowercased().replacingOccurrences(of: " ", with: "-") }
    public var isDark: Bool { appearance.lowercased() == "dark" }
    public var nsAppearance: NSAppearance { NSAppearance(named: isDark ? .darkAqua : .aqua) ?? NSAppearance(named: .aqua)! }

    public static let materialNames = ["hudwindow", "popover", "menu", "sidebar", "underwindowbackground", "headerview", "glass"]

    /// Used when no theme file can be read, and as the source of defaults for missing keys.
    /// Claude Dark's values, with the SPEC 19 metrics (design/launchbar-mockups/README.md).
    public static let fallback = Theme(
        name: "Claude Dark", appearance: "dark", material: nil,
        window: .init(background: "#262624FF", borderColor: "#FAF9F514", borderWidth: 0.5, cornerRadius: 16,
                      width: 680, paddingH: 8, paddingV: 8),
        search: .init(background: "#30302EFF", text: "#FAF9F5FF", placeholder: "#B0AEA5FF", selection: "#D9775766",
                      caret: "#D97757FF", font: "System", fontSize: 22, cornerRadius: 8,
                      paddingH: 12, paddingV: 8, spacing: 8),
        row: .init(height: 44, cornerRadius: 8, paddingH: 8, iconSize: 32, iconPadding: 8, textSpacing: 1,
                   selectedBackground: "#D97757FF", iconPlaceholder: "#FAF9F51F",
                   title: .init(font: "System", size: 15, color: "#F0EEE6FF", selectedColor: "#141413FF"),
                   subtitle: .init(font: "System", size: 13, color: "#B0AEA5FF", selectedColor: "#141413D9"),
                   shortcut: .init(font: "System", size: 12, color: "#FAF9F566", selectedColor: "#141413BF")),
        list: .init(indicatorColor: "#B0AEA599", indicatorWidth: 3, separatorColor: "#FAF9F514", showsShortcuts: false),
        header: .init(height: 56, iconSize: 40, font: "System Semibold", placeholderFont: "System", size: 22, typedSize: 15))
}

/// What happened while reading one theme file.
public struct ThemeLoadReport: Sendable, Equatable {
    public var file: String
    /// Bad values that were replaced, or why the file was skipped. Shown to the user.
    public var problems: [String] = []
    /// Keys the file does not have; they took the built-in default. Normal for older files.
    public var defaulted: [String] = []
    public var skipped = false
}

// MARK: - Tolerant reading

extension Theme {
    /// Reads theme JSON. Returns nil (with the reason in the report) only when the
    /// data is not a JSON object; anything else yields a usable theme.
    public static func parse(_ data: Data, fileName: String, defaults: Theme = .fallback) -> (theme: Theme?, report: ThemeLoadReport) {
        let box = ReportBox(ThemeLoadReport(file: fileName))
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            box.report.problems.append("not a JSON object; skipped")
            box.report.skipped = true
            return (nil, box.report)
        }
        var t = defaults
        let r = Reader(object: object, path: "", box: box)
        let stem = (fileName as NSString).deletingPathExtension
        if let n = object["name"] as? String, !n.isEmpty { t.name = n } else {
            t.name = stem.isEmpty ? defaults.name : stem
            box.report.defaulted.append("name")
        }
        t.appearance = r.string("appearance", t.appearance)
        if let m = object["material"] {
            if let s = m as? String { t.material = s } else if m is NSNull { t.material = nil } else {
                box.report.problems.append("material is not a string; using an opaque panel")
                t.material = nil
            }
        } else {
            t.material = nil  // absent means opaque, not "whatever the default theme uses"
        }

        let w = r.child("window")
        t.window.background = w.string("background", t.window.background)
        t.window.borderColor = w.string("borderColor", t.window.borderColor)
        t.window.borderWidth = w.number("borderWidth", t.window.borderWidth, 0...12)
        t.window.cornerRadius = w.number("cornerRadius", t.window.cornerRadius, 0...60)
        t.window.width = w.number("width", t.window.width, 320...1600)
        t.window.paddingH = w.number("paddingH", t.window.paddingH, 0...60)
        t.window.paddingV = w.number("paddingV", t.window.paddingV, 0...60)

        let s = r.child("search")
        t.search.background = s.string("background", t.search.background)
        t.search.text = s.string("text", t.search.text)
        t.search.placeholder = s.string("placeholder", t.search.placeholder)
        t.search.selection = s.string("selection", t.search.selection)
        t.search.caret = s.string("caret", t.search.caret)
        t.search.font = s.string("font", t.search.font)
        t.search.fontSize = s.number("fontSize", t.search.fontSize, 10...72)
        t.search.cornerRadius = s.number("cornerRadius", t.search.cornerRadius, 0...60)
        t.search.paddingH = s.number("paddingH", t.search.paddingH, 0...60)
        t.search.paddingV = s.number("paddingV", t.search.paddingV, 0...60)
        t.search.spacing = s.number("spacing", t.search.spacing, 0...60)

        let row = r.child("row")
        t.row.height = row.number("height", t.row.height, 24...160)
        t.row.cornerRadius = row.number("cornerRadius", t.row.cornerRadius, 0...60)
        t.row.paddingH = row.number("paddingH", t.row.paddingH, 0...60)
        t.row.iconSize = row.number("iconSize", t.row.iconSize, 8...128)
        t.row.iconPadding = row.number("iconPadding", t.row.iconPadding, 0...60)
        t.row.textSpacing = row.number("textSpacing", t.row.textSpacing, 0...30)
        t.row.selectedBackground = row.string("selectedBackground", t.row.selectedBackground)
        t.row.iconPlaceholder = row.string("iconPlaceholder", t.row.iconPlaceholder)
        func text(_ key: String, _ d: TextStyle) -> TextStyle {
            let c = row.child(key)
            return TextStyle(font: c.string("font", d.font), size: c.number("size", d.size, 6...72),
                             color: c.string("color", d.color), selectedColor: c.string("selectedColor", d.selectedColor))
        }
        t.row.title = text("title", t.row.title)
        t.row.subtitle = text("subtitle", t.row.subtitle)
        t.row.shortcut = text("shortcut", t.row.shortcut)
        // A file without a caret colour takes its accent rather than Claude's clay from the
        // fallback: the system accent where its selection follows the system's, otherwise its own
        // selected-row colour (the caret is the accent, as in any Mac text field). That colour is
        // taken opaque: a selection is often a faint tint, and a caret drawn in it would vanish.
        if s.object?["caret"] == nil {
            if !ThemeColor.isSystem(t.row.selectedBackground), let fill = RGBA(hex: t.row.selectedBackground) {
                t.search.caret = RGBA(r: fill.r, g: fill.g, b: fill.b, a: 1).hex
            } else {
                t.search.caret = ThemeColor.accentToken
            }
        }

        // Added after the first theme files were written: a file without it still loads.
        // Its default follows the file's own subtitle colour when that is a plain hex colour.
        let list = r.child("list")
        var indicatorDefault = defaults.list.indicatorColor
        if let sub = RGBA(hex: t.row.subtitle.color) { indicatorDefault = RGBA(r: sub.r, g: sub.g, b: sub.b, a: sub.a * 0.5).hex }
        t.list.indicatorColor = list.string("indicatorColor", indicatorDefault)
        t.list.indicatorWidth = list.number("indicatorWidth", t.list.indicatorWidth, 1...12)
        // A file without it gets its own title colour at 8 %, so a light theme's lines show on it.
        var separatorDefault = defaults.list.separatorColor
        if let title = RGBA(hex: t.row.title.color) { separatorDefault = RGBA(r: title.r, g: title.g, b: title.b, a: 0.08).hex }
        else if ThemeColor.isSystem(t.row.title.color) { separatorDefault = "system:separatorColor" }
        t.list.separatorColor = list.string("separatorColor", separatorDefault)
        t.list.showsShortcuts = list.bool("showsShortcuts", t.list.showsShortcuts)

        // Added with the SPEC 19 header: a file without it takes the defaults.
        let header = r.child("header")
        t.header.height = header.number("height", t.header.height, 32...120)
        t.header.iconSize = header.number("iconSize", t.header.iconSize, 16...96)
        t.header.font = header.string("font", t.header.font)
        t.header.placeholderFont = header.string("placeholderFont", t.header.placeholderFont)
        t.header.size = header.number("size", t.header.size, 10...48)
        t.header.typedSize = header.number("typedSize", t.header.typedSize, 8...32)

        box.report.problems += t.repair(defaults: defaults)
        return (t, box.report)
    }

    private final class ReportBox {
        var report: ThemeLoadReport
        init(_ report: ThemeLoadReport) { self.report = report }
    }

    /// Reads values out of a JSON object, substituting the default and noting why.
    private struct Reader {
        let object: [String: Any]?
        let path: String
        let box: ReportBox
        func here(_ key: String) -> String { path.isEmpty ? key : path + "." + key }

        func child(_ key: String) -> Reader {
            guard let object else { return Reader(object: nil, path: here(key), box: box) }
            guard let value = object[key] else {
                box.report.defaulted.append(here(key))
                return Reader(object: nil, path: here(key), box: box)
            }
            guard let dict = value as? [String: Any] else {
                box.report.problems.append("\(here(key)) is not an object; using the defaults for everything in it")
                return Reader(object: nil, path: here(key), box: box)
            }
            return Reader(object: dict, path: here(key), box: box)
        }
        func string(_ key: String, _ fallback: String) -> String {
            guard let object else { return fallback }
            guard let value = object[key] else { box.report.defaulted.append(here(key)); return fallback }
            guard let s = value as? String else {
                box.report.problems.append("\(here(key)) is not a string; using \(fallback)")
                return fallback
            }
            return s
        }
        func number(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            guard let object else { return fallback }
            guard let value = object[key] else { box.report.defaulted.append(here(key)); return fallback }
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else {
                box.report.problems.append("\(here(key)) is not a number; using \(fallback)")
                return fallback
            }
            let v = n.doubleValue
            guard range.contains(v) else {
                let clamped = min(max(v, range.lowerBound), range.upperBound)
                box.report.problems.append("\(here(key)) \(v) is outside \(range.lowerBound)-\(range.upperBound); using \(clamped)")
                return clamped
            }
            return v
        }
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            guard let object else { return fallback }
            guard let value = object[key] else { box.report.defaulted.append(here(key)); return fallback }
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                box.report.problems.append("\(here(key)) is not true or false; using \(fallback)")
                return fallback
            }
            return n.boolValue
        }
    }

    /// Every colour token, with the path a report line names it by.
    static var colourFields: [(path: String, keyPath: WritableKeyPath<Theme, String>)] { [
        ("window.background", \.window.background), ("window.borderColor", \.window.borderColor),
        ("search.background", \.search.background), ("search.text", \.search.text),
        ("search.placeholder", \.search.placeholder), ("search.selection", \.search.selection),
        ("search.caret", \.search.caret), ("row.selectedBackground", \.row.selectedBackground),
        ("row.iconPlaceholder", \.row.iconPlaceholder),
        ("row.title.color", \.row.title.color), ("row.title.selectedColor", \.row.title.selectedColor),
        ("row.subtitle.color", \.row.subtitle.color), ("row.subtitle.selectedColor", \.row.subtitle.selectedColor),
        ("row.shortcut.color", \.row.shortcut.color), ("row.shortcut.selectedColor", \.row.shortcut.selectedColor),
        ("list.indicatorColor", \.list.indicatorColor), ("list.separatorColor", \.list.separatorColor),
    ] }
    static var fontFields: [(path: String, keyPath: WritableKeyPath<Theme, String>)] { [
        ("search.font", \.search.font), ("row.title.font", \.row.title.font),
        ("row.subtitle.font", \.row.subtitle.font), ("row.shortcut.font", \.row.shortcut.font),
        ("header.font", \.header.font), ("header.placeholderFont", \.header.placeholderFont),
    ] }

    /// Replaces values the panel cannot use and returns one line per replacement,
    /// so a bad file is reported instead of drawn in a placeholder colour.
    public mutating func repair(defaults: Theme = .fallback) -> [String] {
        var problems: [String] = []
        if !["light", "dark"].contains(appearance.lowercased()) {
            problems.append("appearance \"\(appearance)\" is not light or dark; using \(defaults.appearance)")
            appearance = defaults.appearance
        }
        if let m = material, !Theme.materialNames.contains(m.lowercased()) {
            problems.append("unknown material \"\(m)\"; using popover (known: \(Theme.materialNames.joined(separator: ", ")))")
            material = "popover"
        }
        let look = nsAppearance
        for field in Theme.colourFields where ThemeColor.resolve(self[keyPath: field.keyPath], appearance: look) == nil {
            let replacement = defaults[keyPath: field.keyPath]
            problems.append("bad colour \"\(self[keyPath: field.keyPath])\" at \(field.path); using \(replacement)")
            self[keyPath: field.keyPath] = replacement
        }
        for field in Theme.fontFields where !ThemeFont.resolves(self[keyPath: field.keyPath]) {
            problems.append("font \"\(self[keyPath: field.keyPath])\" at \(field.path) was not found; using System")
            self[keyPath: field.keyPath] = "System"
        }
        return problems
    }
}

// MARK: - Colour maths

public struct RGBA: Sendable, Equatable {
    public var r, g, b, a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }

    /// "#RRGGBB" or "#RRGGBBAA".
    public init?(hex: String) {
        var s = Substring(hex)
        guard s.hasPrefix("#") else { return nil }
        s = s.dropFirst()
        guard s.count == 6 || s.count == 8, s.allSatisfy(\.isHexDigit), let v = UInt64(s, radix: 16) else { return nil }
        let rgba = s.count == 6 ? (v << 8) | 0xFF : v
        r = Double((rgba >> 24) & 0xFF) / 255
        g = Double((rgba >> 16) & 0xFF) / 255
        b = Double((rgba >> 8) & 0xFF) / 255
        a = Double(rgba & 0xFF) / 255
    }

    public var hex: String {
        func c(_ v: Double) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X%02X", c(r), c(g), c(b), c(a))
    }

    /// Source-over compositing onto an opaque backdrop.
    public func over(_ bg: RGBA) -> RGBA {
        RGBA(r: r * a + bg.r * (1 - a), g: g * a + bg.g * (1 - a), b: b * a + bg.b * (1 - a), a: 1)
    }

    /// WCAG 2.x relative luminance (alpha ignored; composite first).
    public var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public static func contrast(_ x: RGBA, _ y: RGBA) -> Double {
        let a = x.luminance, b = y.luminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    public var nsColor: NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: a) }
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// Colour tokens: hex, or a system colour by name.
public enum ThemeColor {
    public static let systemPrefix = "system:"
    /// The user's accent colour (System Settings > Appearance), the caret's colour in the System themes.
    public static let accentToken = "system:controlAccentColor"

    public static func isSystem(_ token: String) -> Bool { token.lowercased().hasPrefix(systemPrefix) }

    /// The system colours a theme may name, e.g. "system:controlAccentColor".
    public static func system(_ name: String) -> NSColor? {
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
        case "quaternarylabelcolor": return .quaternaryLabelColor
        case "windowbackgroundcolor": return .windowBackgroundColor
        case "systemorangecolor": return .systemOrange
        case "systemredcolor": return .systemRed
        default: return nil
        }
    }

    /// nil when the token is neither a hex colour nor a known system colour.
    /// System colours are resolved under `appearance` (the panel's, not the app's)
    /// to fixed sRGB components, so layers, Core Text and the contrast maths all
    /// see the same value. They follow the user's accent and contrast settings.
    public static func resolve(_ token: String, appearance: NSAppearance) -> RGBA? {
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

public enum ThemeFont {
    public static func resolve(_ name: String, size: CGFloat) -> NSFont {
        lookUp(name, size: size) ?? .systemFont(ofSize: size)
    }

    public static func resolves(_ name: String) -> Bool { lookUp(name, size: 12) != nil }

    /// "System" plus optional weight/design words, a PostScript name, or a family name.
    private static func lookUp(_ name: String, size: CGFloat) -> NSFont? {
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
}

// MARK: - Contrast

public struct ContrastPair: Sendable, Equatable {
    public var pair: String
    public var ratio: Double
    /// 4.5 for text (WCAG 1.4.3), 3 for the caret and the selection fill (WCAG 1.4.11).
    public var required: Double
    /// Text pairs are requirements; the 3:1 pairs carry state and are reported.
    public var isText: Bool
    /// True when a system colour is involved, so the ratio follows the user's accent and contrast settings.
    public var dependsOnSystemColours: Bool
    public var passes: Bool { ratio >= required }
}

extension Theme {
    private func c(_ token: String) -> RGBA {
        ThemeColor.resolve(token, appearance: nsAppearance) ?? RGBA(r: 0.5, g: 0.5, b: 0.5)
    }

    /// What the window colour sits on. For material themes the real backdrop is
    /// whatever is behind the panel after the system blur; this nominal grey is a
    /// stand-in used by both the contrast maths and the off-screen snapshots, so
    /// the two always describe the same picture.
    public var nominalBackdrop: RGBA {
        material == nil ? RGBA(r: 0, g: 0, b: 0)
            : (isDark ? RGBA(r: 0.125, g: 0.125, b: 0.125) : RGBA(r: 0.91, g: 0.91, b: 0.91))
    }

    /// The window colour as drawn (tint over the nominal backdrop).
    public var resolvedWindowBackground: RGBA { c(window.background).over(nominalBackdrop) }

    /// The search box's colour as drawn (its fill over the window).
    public var resolvedSearchBackground: RGBA { c(search.background).over(resolvedWindowBackground) }

    /// WCAG contrast ratios for every text/background pair the panel draws, plus
    /// the non-text pairs that carry state (caret, selected-row fill).
    public func contrastReport() -> [ContrastPair] {
        let base = resolvedWindowBackground
        let searchBG = c(search.background).over(base)
        let selBG = c(row.selectedBackground).over(base)
        let highlight = c(search.selection).over(searchBG)
        var out: [ContrastPair] = []
        func add(_ pair: String, _ fg: String, on bg: RGBA, _ required: Double, _ isText: Bool, _ involved: [String]) {
            out.append(ContrastPair(pair: pair, ratio: RGBA.contrast(c(fg).over(bg), bg), required: required, isText: isText,
                                    dependsOnSystemColours: involved.contains(where: ThemeColor.isSystem)))
        }
        let win = [window.background]
        add("search text / search box", search.text, on: searchBG, 4.5, true, win + [search.text, search.background])
        add("placeholder / search box", search.placeholder, on: searchBG, 4.5, true, win + [search.placeholder, search.background])
        add("search text / text selection", search.text, on: highlight, 4.5, true,
            win + [search.text, search.background, search.selection])
        // Hints ("⌘1", "Tab ⇥") need 3:1 (DESIGN 2.7); they are off unless the theme shows them.
        for (label, st, need) in [("title", row.title, 4.5), ("subtitle", row.subtitle, 4.5), ("shortcut", row.shortcut, 3.0)] {
            add("\(label) / window", st.color, on: base, need, true, win + [st.color])
            add("\(label) selected / selected row", st.selectedColor, on: selBG, need, true,
                win + [st.selectedColor, row.selectedBackground])
        }
        add("caret / search box", search.caret, on: searchBG, 3, false, win + [search.caret, search.background])
        out.append(ContrastPair(pair: "selected row fill / window", ratio: RGBA.contrast(selBG, base), required: 3,
                                isText: false, dependsOnSystemColours: (win + [row.selectedBackground]).contains(where: ThemeColor.isSystem)))
        add("position indicator / window", list.indicatorColor, on: base, 3, false, win + [list.indicatorColor])
        return out
    }
}
