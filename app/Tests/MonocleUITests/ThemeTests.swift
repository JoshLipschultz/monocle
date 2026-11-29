import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

@MainActor
final class ThemeTests: XCTestCase {
    func shipped() -> ThemeStore { ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil) }

    func testTheSixShippedThemesLoadCleanly() throws {
        let store = shipped()
        XCTAssertEqual(store.themes.map(\.name), ["Claude Dark", "Claude Light", "Claude Code", "System Light", "System Dark", "Monocle"])
        // The list a pop-up shows has one more entry, which is not a file: "System" follows the Mac.
        XCTAssertEqual(store.themeNames, ["Claude Dark", "Claude Light", "Claude Code", "System", "System Light", "System Dark", "Monocle"])
        XCTAssertEqual(store.themeProblems, [], "a shipped theme has a bad value")
        // Every shipped file states every token: nothing was silently defaulted.
        for (theme, report) in ThemeStore.load(directory: shippedThemes) {
            XCTAssertNotNil(theme)
            XCTAssertEqual(report.defaulted.filter { $0 != "material" }, [], "\(report.file) relies on defaults")
        }
        // The default is "System" (SPEC 18): System Light on a light Mac, System Dark on a dark one.
        XCTAssertEqual(store.defaultTheme.name, "System Light")
        XCTAssertEqual(store.find("claude-light")?.name, "Claude Light")
        XCTAssertEqual(store.theme(named: "No Such Theme").name, "System Light")
        store.systemIsDark = { true }
        XCTAssertEqual(store.defaultTheme.name, "System Dark")
        XCTAssertEqual(store.theme(named: Settings().themeName).name, "System Dark", "a fresh install follows the Mac")
        XCTAssertEqual(store.find("Claude Dark"), Theme.fallback, "the built-in fallback is Claude Dark")
    }

    func testReviewFixesToTheShippedThemes() throws {
        let store = shipped()
        // Claude Light: the selection is the clay orange with dark text, as in Claude Dark.
        let light = try XCTUnwrap(store.find("Claude Light"))
        XCTAssertEqual(light.row.selectedBackground, "#D97757FF")
        XCTAssertEqual(light.row.title.selectedColor, "#141413FF")
        XCTAssertEqual(light.row.selectedBackground, store.find("Claude Dark")?.row.selectedBackground)
        // Claude Code: the selected row is a real fill, not a near-black grey.
        let code = try XCTUnwrap(store.find("Claude Code"))
        XCTAssertEqual(code.row.selectedBackground, "#D97757FF")
        let fill = try XCTUnwrap(code.contrastReport().first { $0.pair == "selected row fill / window" })
        XCTAssertGreaterThan(fill.ratio, 4.5)
        // System themes: system colours for text and selection; Liquid Glass or classic vibrancy
        // (SPEC 18, the Settings value "panelMaterial"), with no tint over either.
        let sl = try XCTUnwrap(store.find("System Light")), sd = try XCTUnwrap(store.find("System Dark"))
        for t in [sl, sd] {
            XCTAssertEqual(t.material, "glass")
            XCTAssertTrue(ThemeColor.isSystem(t.row.selectedBackground))
            XCTAssertTrue(ThemeColor.isSystem(t.row.title.color))
            XCTAssertTrue(ThemeColor.isSystem(t.search.caret))
            XCTAssertTrue(ThemeColor.isSystem(t.search.selection))
            XCTAssertEqual(try XCTUnwrap(RGBA(hex: t.window.background)).a, 0, "the material does the work")
            XCTAssertEqual(ThemeStyle(t).backdrop, .glass, "glass is the standard")
            XCTAssertEqual(ThemeStyle(t, material: .glass).backdrop, .glass)
            XCTAssertEqual(ThemeStyle(t, material: .vibrancy).backdrop, .material(PanelMaterial.vibrancyMaterial))
            // Clear glass: the same glass backdrop in its clear style, with a dimming veil.
            let clear = ThemeStyle(t, material: .clearGlass)
            XCTAssertEqual(clear.backdrop, .glass)
            XCTAssertEqual(clear.glassStyle, .clear)
            let veil = try XCTUnwrap(clear.glassTint?.usingColorSpace(.genericGray))
            XCTAssertEqual(veil.whiteComponent, t.isDark ? 0 : 1, "dark veil on dark, light on light")
            XCTAssertEqual(ThemeStyle(t, material: .glass).glassStyle, .regular)
            XCTAssertNil(ThemeStyle(t, material: .glass).glassTint)
        }
        XCTAssertEqual(ThemeStyle(try XCTUnwrap(store.find("Claude Dark")), material: .clearGlass).backdrop, .opaque)
        XCTAssertEqual(PanelMaterial(PanelMaterialSetting.clearGlass), .clearGlass)
        let stored = try JSONDecoder().decode(Settings.self, from: Data(#"{"panelMaterial": "ClearGlass"}"#.utf8))
        XCTAssertEqual(stored.panelMaterial, .clearGlass)
        // A brand theme is opaque whatever the choice.
        let dark = try XCTUnwrap(store.find("Claude Dark"))
        XCTAssertEqual(ThemeStyle(dark, material: .vibrancy).backdrop, .opaque)
        XCTAssertEqual(ThemeStyle(dark, material: .glass).backdrop, .opaque)
        // The Settings value.
        XCTAssertEqual(PanelMaterial(PanelMaterialSetting.glass), .glass)
        XCTAssertEqual(PanelMaterial(PanelMaterialSetting.vibrancy), .vibrancy)
        XCTAssertEqual(PanelMaterial(Settings().panelMaterial), .standard)
        // The SPEC 19 metrics (design/launchbar-mockups/README.md) in every theme.
        for t in store.themes {
            XCTAssertEqual(t.window.width, 680, t.name)
            XCTAssertEqual(t.window.paddingH, 8, t.name)
            XCTAssertEqual(t.window.paddingV, 8, t.name)
            XCTAssertEqual(t.header.height, 56, t.name)
            XCTAssertEqual(t.header.iconSize, 40, t.name)
            XCTAssertEqual(t.header.size, 22, t.name)
            XCTAssertEqual(t.header.typedSize, 15, t.name)
            XCTAssertEqual(t.search.fontSize, 22, t.name)
            XCTAssertEqual(t.row.height, 44, t.name)
            XCTAssertEqual(t.row.iconSize, 32, t.name)
            XCTAssertEqual(t.row.title.size, 15, t.name)
            XCTAssertEqual(t.row.subtitle.size, 13, t.name)
            XCTAssertFalse(t.list.showsShortcuts, "\(t.name): no Command-digit hints by default (SPEC 19)")
            // Concentric: the field box and the selection are R − 8 (never below 4).
            XCTAssertEqual(t.search.cornerRadius, max(4, t.window.cornerRadius - 8), t.name)
            XCTAssertEqual(t.row.cornerRadius, max(4, t.window.cornerRadius - 8), t.name)
        }
        // The Command glyph is drawn in a system font everywhere, so it matches the digit.
        for t in store.themes { XCTAssertTrue(t.row.shortcut.font.hasPrefix("System"), t.name) }
        // Inner radii never exceed the window's.
        for t in store.themes {
            XCTAssertLessThanOrEqual(t.row.cornerRadius, t.window.cornerRadius, t.name)
            XCTAssertLessThanOrEqual(t.search.cornerRadius, t.window.cornerRadius, t.name)
        }
    }

    /// Pairs that are under their requirement and accepted, by theme and pair, with the reason.
    /// Everything else must meet 4.5:1 (text) or 3:1 (state and position marks).
    static let acceptedContrastExceptions: [String: String] = [
        // The brief asks for exactly this clay orange; the dark text on it is 5.9:1 and the fill is unmistakable.
        "Claude Light | selected row fill / window": "clay #D97757 on ivory is 2.96:1",
    ]

    func testContrastOfAllSixThemes() throws {
        var systemPairsUnderRequirement: [String] = []
        for theme in shipped().themes {
            let report = theme.contrastReport()
            XCTAssertEqual(report.count, 12)
            XCTAssertTrue(report.contains { $0.pair == "position indicator / window" && !$0.isText })
            for pair in report {
                let label = "\(theme.name): \(pair.pair) is \(String(format: "%.2f", pair.ratio)):1"
                let key = "\(theme.name) | \(pair.pair)"
                if pair.dependsOnSystemColours {
                    // These follow this Mac's accent colour and contrast setting and are measured against a
                    // nominal backdrop (the real one is a blur of whatever is behind the panel), so a hard
                    // 3:1 would make the suite depend on a system setting. A floor is asserted, and every
                    // pair under its requirement is listed below instead of being passed over in silence.
                    XCTAssertGreaterThanOrEqual(pair.ratio, pair.isText ? 3 : 1.3, label + " (system colours)")
                    if !pair.passes { systemPairsUnderRequirement.append(label + " (needs \(pair.required))") }
                } else if let reason = Self.acceptedContrastExceptions[key] {
                    XCTAssertFalse(pair.passes, label + ": listed as an exception (\(reason)) but it passes; remove it from the list")
                    XCTAssertEqual(pair.ratio, 2.96, accuracy: 0.03, label)
                } else {
                    XCTAssertGreaterThanOrEqual(pair.ratio, pair.required, label + ", needs \(pair.required):1")
                }
            }
        }
        // Printed on every run: the system-theme pairs that are under 3:1 or 4.5:1 with THIS Mac's colours.
        print("CONTRAST system-colour pairs under their requirement on this Mac: "
              + (systemPairsUnderRequirement.isEmpty ? "none" : systemPairsUnderRequirement.joined(separator: "; ")))
        // The maths itself.
        XCTAssertEqual(RGBA.contrast(RGBA(hex: "#000000")!, RGBA(hex: "#FFFFFF")!), 21, accuracy: 0.001)
        XCTAssertEqual(RGBA.contrast(RGBA(hex: "#141413")!, RGBA(hex: "#D97757")!), 5.90, accuracy: 0.02)
        XCTAssertEqual(RGBA(hex: "#FF000080")!.over(RGBA(hex: "#000000")!).r, 128.0 / 255, accuracy: 0.001)
        XCTAssertNil(RGBA(hex: "D97757"))
        XCTAssertNil(RGBA(hex: "#D9775"))
        XCTAssertNil(RGBA(hex: "#GGGGGG"))
        XCTAssertEqual(RGBA(hex: "#D97757")!.hex, "#D97757FF")
    }

    func testAFileWrittenBeforeATokenExistedStillLoads() throws {
        // The prototype's format: no "list" section at all.
        let old = """
        { "name": "Old Format", "appearance": "light",
          "window": { "background": "#FFFFFFFF", "borderColor": "#00000020", "borderWidth": 1, "cornerRadius": 12, "width": 640, "paddingH": 8, "paddingV": 8 },
          "search": { "background": "#EEEEEEFF", "text": "#000000FF", "placeholder": "#555555FF", "selection": "#0000FF40", "caret": "#000000FF", "font": "System", "fontSize": 24, "cornerRadius": 6, "paddingH": 10, "paddingV": 6, "spacing": 6 },
          "row": { "height": 44, "cornerRadius": 6, "paddingH": 8, "iconSize": 32, "iconPadding": 8, "textSpacing": 1,
                   "selectedBackground": "#0058D0FF", "iconPlaceholder": "#00000020",
                   "title": { "font": "System", "size": 15, "color": "#000000FF", "selectedColor": "#FFFFFFFF" },
                   "subtitle": { "font": "System", "size": 11, "color": "#444444FF", "selectedColor": "#FFFFFFFF" },
                   "shortcut": { "font": "System", "size": 12, "color": "#444444FF", "selectedColor": "#FFFFFFFF" } } }
        """
        let (theme, report) = Theme.parse(Data(old.utf8), fileName: "old-format.json")
        let t = try XCTUnwrap(theme)
        XCTAssertEqual(report.problems, [])
        XCTAssertEqual(report.defaulted, ["list", "header"])
        XCTAssertEqual(t.name, "Old Format")
        XCTAssertEqual(t.window.width, 640)
        XCTAssertNil(t.material)
        XCTAssertEqual(t.list.indicatorWidth, Theme.fallback.list.indicatorWidth)
        XCTAssertEqual(t.list.indicatorColor, "#44444480", "the new token's default follows the file's own subtitle colour")
        XCTAssertEqual(t.list.separatorColor, "#00000014", "and the separators follow its title colour")
        XCTAssertFalse(t.list.showsShortcuts)
        XCTAssertEqual(t.header, Theme.fallback.header)
        // It renders.
        XCTAssertNotNil(LauncherContentView(theme: t, visibleRows: 5, scale: 2).renderImage())
    }

    func testBadValuesAreReplacedAndReportedNeverDrawnAsIs() throws {
        let bad = """
        { "appearance": "sepia", "material": "liquidGlass", "futureKey": {"x": 1},
          "window": { "background": "notacolor", "width": "wide", "cornerRadius": 9000, "borderWidth": true },
          "search": { "font": "No Such Font Family", "caret": "system:noSuchColor", "fontSize": null },
          "row": "rows", "list": { "indicatorWidth": -4 } }
        """
        let (theme, report) = Theme.parse(Data(bad.utf8), fileName: "bad.json")
        let t = try XCTUnwrap(theme)
        XCTAssertEqual(t.name, "bad", "a file without a name is called after the file")
        XCTAssertEqual(t.appearance, "dark")
        XCTAssertEqual(t.material, "popover")
        XCTAssertEqual(t.window.background, Theme.fallback.window.background)
        XCTAssertEqual(t.window.width, Theme.fallback.window.width)
        XCTAssertEqual(t.window.cornerRadius, 60)
        XCTAssertEqual(t.window.borderWidth, Theme.fallback.window.borderWidth)
        XCTAssertEqual(t.search.font, "System")
        XCTAssertEqual(t.search.caret, Theme.fallback.search.caret)
        XCTAssertEqual(t.search.fontSize, Theme.fallback.search.fontSize)
        XCTAssertEqual(t.row, Theme.fallback.row)
        XCTAssertEqual(t.list.indicatorWidth, 1)
        let text = report.problems.joined(separator: "\n")
        for needle in ["appearance \"sepia\"", "unknown material \"liquidGlass\"", "bad colour \"notacolor\" at window.background",
                       "window.width is not a number", "window.cornerRadius 9000.0 is outside", "window.borderWidth is not a number",
                       "font \"No Such Font Family\" at search.font", "bad colour \"system:noSuchColor\" at search.caret",
                       "search.fontSize is not a number", "row is not an object", "list.indicatorWidth -4.0 is outside"] {
            XCTAssertTrue(text.contains(needle), "missing report line for: \(needle)\n\(text)")
        }
        XCTAssertEqual(report.problems.count, 11)
        // Every colour the repaired theme holds resolves.
        for field in Theme.colourFields {
            XCTAssertNotNil(ThemeColor.resolve(t[keyPath: field.keyPath], appearance: t.nsAppearance), field.path)
        }
        // Not JSON, or not an object: skipped with a reason.
        for junk in ["{ not json", "[1, 2, 3]", ""] {
            let r = Theme.parse(Data(junk.utf8), fileName: "junk.json")
            XCTAssertNil(r.theme)
            XCTAssertTrue(r.report.skipped)
            XCTAssertEqual(r.report.problems.count, 1)
        }
        // An empty object is the built-in theme under the file's name.
        let empty = try XCTUnwrap(Theme.parse(Data("{}".utf8), fileName: "mine.json").theme)
        XCTAssertEqual(empty.name, "mine")
        XCTAssertEqual(empty.row, Theme.fallback.row)
    }

    /// "System" is System Light or System Dark, whichever the Mac is in at the moment it is asked.
    func testTheSystemThemeFollowsTheMacsAppearance() throws {
        let store = shipped()
        var dark = false
        store.systemIsDark = { dark }
        XCTAssertTrue(store.offersAutomatic)
        XCTAssertTrue(store.isAutomatic("System"))
        XCTAssertTrue(store.isAutomatic("system"))
        XCTAssertFalse(store.isAutomatic("System Light"))
        XCTAssertEqual(store.theme(named: "System").name, "System Light")
        XCTAssertEqual(store.find("system")?.appearance, "light")
        dark = true
        XCTAssertEqual(store.theme(named: "System").name, "System Dark")
        XCTAssertEqual(store.find("System")?.appearance, "dark")
        // The fixed entries stay what they say, whatever the Mac does.
        XCTAssertEqual(store.theme(named: "System Light").name, "System Light")
        XCTAssertEqual(store.theme(named: "Claude Dark").name, "Claude Dark")

        // A theme file that takes the name for itself wins, and nothing is offered twice.
        let storage = StorageRoot(url: makeTempDir())
        try FileManager.default.createDirectory(at: storage.themesDirectory, withIntermediateDirectories: true)
        try Data(##"{"name":"System","appearance":"light","window":{"background":"#112233FF"}}"##.utf8)
            .write(to: storage.themesDirectory.appendingPathComponent("system.json"))
        let own = ThemeStore(shippedDirectory: shippedThemes, userDirectory: storage.themesDirectory)
        own.systemIsDark = { true }
        XCTAssertFalse(own.offersAutomatic)
        XCTAssertEqual(own.themeNames.filter { $0 == "System" }.count, 1)
        XCTAssertEqual(own.theme(named: "System").window.background, "#112233FF")
        // Without both system themes there is nothing to follow with.
        let none = ThemeStore(shippedDirectory: storage.url.appendingPathComponent("missing"), userDirectory: nil)
        XCTAssertFalse(none.offersAutomatic)
        XCTAssertEqual(none.theme(named: "System").name, "Claude Dark")
    }

    func testUserThemesAreLoadedFromTheStorageRoot() throws {
        let storage = StorageRoot(url: makeTempDir())
        try FileManager.default.createDirectory(at: storage.themesDirectory, withIntermediateDirectories: true)
        try Data(##"{"name":"Mine","appearance":"light","window":{"background":"#FFEEDDFF"}}"##.utf8)
            .write(to: storage.themesDirectory.appendingPathComponent("mine.json"))
        try Data(##"{"name":"Monocle","window":{"background":"#010203FF"}}"##.utf8)
            .write(to: storage.themesDirectory.appendingPathComponent("override.json"))
        try Data("garbage".utf8).write(to: storage.themesDirectory.appendingPathComponent("broken.json"))
        try Data("ignored".utf8).write(to: storage.themesDirectory.appendingPathComponent("notes.txt"))

        let store = ThemeStore(shippedDirectory: shippedThemes, userDirectory: storage.themesDirectory)
        XCTAssertEqual(store.themeNames, ["Claude Dark", "Claude Light", "Claude Code", "System", "System Light", "System Dark", "Monocle", "Mine"])
        XCTAssertEqual(store.find("Mine")?.window.background, "#FFEEDDFF")
        XCTAssertEqual(store.find("Monocle")?.window.background, "#010203FF", "a user file with a shipped name replaces it")
        XCTAssertEqual(store.themeProblems, ["broken.json: not a JSON object; skipped"])

        // No folders at all: the built-in theme.
        let none = ThemeStore(shippedDirectory: storage.url.appendingPathComponent("missing"), userDirectory: nil)
        XCTAssertEqual(none.themeNames, ["Claude Dark"])
    }

    func testFontsAndSystemColours() {
        XCTAssertTrue(ThemeFont.resolves("System"))
        XCTAssertTrue(ThemeFont.resolves("System Rounded Medium"))
        XCTAssertTrue(ThemeFont.resolves("Georgia"))
        XCTAssertTrue(ThemeFont.resolves("Menlo"))
        // The design and weight words take effect, not just "some font came back".
        let plain = ThemeFont.resolve("System", size: 17), rounded = ThemeFont.resolve("System Rounded", size: 17)
        let mono = ThemeFont.resolve("System Mono", size: 17), serif = ThemeFont.resolve("System Serif", size: 17)
        XCTAssertNotEqual(rounded.fontName, plain.fontName)
        XCTAssertTrue(rounded.fontName.contains("Rounded"), rounded.fontName)
        XCTAssertTrue(mono.isFixedPitch || mono.fontName.contains("Mono"), mono.fontName)
        XCTAssertNotEqual(serif.fontName, plain.fontName)
        let medium = ThemeFont.resolve("System Rounded Medium", size: 17)
        XCTAssertTrue(medium.fontName.contains("Rounded"), medium.fontName)
        XCTAssertGreaterThan(NSFontManager.shared.weight(of: ThemeFont.resolve("System Bold", size: 17)), NSFontManager.shared.weight(of: plain))
        XCTAssertGreaterThan(NSFontManager.shared.weight(of: medium), NSFontManager.shared.weight(of: rounded))
        XCTAssertFalse(ThemeFont.resolves("System Wobbly"))
        XCTAssertFalse(ThemeFont.resolves("No Such Font Family"))
        XCTAssertEqual(ThemeFont.resolve("No Such Font Family", size: 13).pointSize, 13)
        let light = NSAppearance(named: .aqua)!, dark = NSAppearance(named: .darkAqua)!
        let l = ThemeColor.resolve("system:labelColor", appearance: light)!, d = ThemeColor.resolve("system:labelColor", appearance: dark)!
        XCTAssertLessThan(l.luminance, 0.2, "label colour under the light appearance is dark")
        XCTAssertGreaterThan(d.luminance, 0.6, "and light under the dark appearance, whatever the app's own appearance is")
        XCTAssertNil(ThemeColor.resolve("system:nope", appearance: light))
        XCTAssertNotNil(ThemeColor.resolve("SYSTEM:controlAccentColor", appearance: light))
    }

    /// Supporting evidence for the one thing the pictures cannot show: on screen, typed text is
    /// drawn by the field editor (an NSTextView), not by the cell. The text system's own baseline
    /// for each search font is the same as the label's, so the two should coincide.
    func testTextSystemBaselineEqualsTheLabelBaselineForEverySearchFont() {
        for theme in shipped().themes {
            let font = ThemeStyle(theme).searchFont
            let label = ThemeStyle.labelMetrics(font)
            let manager = NSLayoutManager()
            XCTAssertEqual(manager.defaultBaselineOffset(for: font).rounded(), label.baselineFromTop, accuracy: 1,
                           "\(theme.name): field editor baseline vs label baseline")
            XCTAssertEqual(ceil(manager.defaultLineHeight(for: font)), label.lineHeight, accuracy: 1, "\(theme.name): line height")
        }
    }

    func testLabelMetricsMatchAppKit() {
        for (name, size) in [("System", 18.0), ("System", 12.0), ("Georgia", 28.0), ("Menlo", 16.0), ("System Rounded Medium", 17.0)] {
            let font = ThemeFont.resolve(name, size: size)
            let m = ThemeStyle.labelMetrics(font)
            let label = NSTextField(labelWithString: "Hxg")
            label.font = font
            XCTAssertEqual(m.lineHeight, ceil(label.fittingSize.height), name)
            label.frame = NSRect(origin: .zero, size: label.fittingSize)
            XCTAssertEqual(m.baselineFromTop, label.firstBaselineOffsetFromTop, name)
            XCTAssertGreaterThan(m.baselineFromTop, m.lineHeight * 0.6)
            XCTAssertLessThan(m.baselineFromTop, m.lineHeight)
        }
    }
}
