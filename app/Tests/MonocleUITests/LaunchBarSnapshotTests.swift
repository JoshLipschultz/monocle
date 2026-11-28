import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// Fixed rows for the SPEC 19 states, shaped like the approved mockups
/// (design/launchbar-mockups/out): made-up applications, files in made-up folders, an answer and
/// its fallback. Every row whose title contains the typed text, in the order given.
@MainActor
final class MockupProvider: Provider {
    let id: ProviderID = "mockup"
    var items: [Item] = []

    func query(_ query: Query, into results: inout [Candidate]) {
        let typed = query.text.lowercased()
        guard !typed.isEmpty else { return }
        for (i, item) in items.enumerated() {
            let words = item.title.lowercased()
            let hit: Bool
            switch item.kind {
            case .calculation: hit = query.text == "12*7+3"
            case .webSearch: hit = item.title.contains("“\(query.text)”")
            // Applications as an abbreviation does ("ch" finds Cache Cleaner and Patch Notes too).
            case .app: hit = words.contains(subsequence: typed)
            default: hit = words.split(separator: " ").contains { $0.hasPrefix(typed) }
            }
            if hit { results.append(Candidate(item: item, score: 10_000 - Int32(i))) }
        }
    }
    func item(for id: ItemID) -> Item? { items.first { $0.id == id } }

    static func app(_ name: String) -> Item {
        Item(id: ItemID(provider: "mockup", key: name), kind: .app, title: name, subtitle: "/Applications/\(name).app",
             icon: .fileIcon(path: "/Applications/\(name).app"), payload: .file(URL(fileURLWithPath: "/Applications/\(name).app")))
    }
    static func file(_ name: String, in folder: String, kind: ItemKind = .file) -> Item {
        let path = "/Users/someone/Documents/\(folder)/\(name)"
        return Item(id: ItemID(provider: "mockup", key: path), kind: kind, title: name, subtitle: "~/Documents/\(folder)",
                    icon: .fileIcon(path: path), payload: .file(URL(fileURLWithPath: path, isDirectory: kind == .folder)))
    }
    static let standard: [Item] = [
        app("Chess"), app("Chronicle"), app("Chalkboard"), app("Chart Studio"), app("Chime Timer"), app("Cache Cleaner"),
        app("Patch Notes"),
        file("Report.pdf", in: "Taxes 2026"), file("Report.pdf", in: "Garden Shed"), file("Reports", in: "Work", kind: .folder),
        file("Report Template.rtf", in: "Templates"), file("Quarterly Report.csv", in: "Work"), file("Reporting Notes.txt", in: "Notes"),
        Item(id: ItemID(provider: "mockup", key: "answer"), kind: .calculation, title: "87", subtitle: "12 × 7 + 3",
             icon: .symbol("equal.square"), payload: .text("87")),
        Item(id: ItemID(provider: "mockup", key: "web"), kind: .webSearch, title: "Search the Web for “12*7+3”",
             subtitle: "google.com", icon: .symbol("magnifyingglass")),
        app("Preview"), app("Pages"),
    ]
}

extension String {
    /// Every character of `other`, in order, with anything between.
    func contains(subsequence other: String) -> Bool {
        var rest = Substring(other)
        for c in self where c == rest.first { rest = rest.dropFirst() }
        return rest.isEmpty
    }
}

/// The Tab list of a file, as in mockup 7.
@MainActor
func mockupFileActions() -> ActionRegistry {
    let registry = ActionRegistry()
    registry.register(ClosureActionProvider { item, _ in
        let entries: [(String, String, String)] = [
            ("open", "Open", "arrow.up.forward.app"), ("reveal", "Show in Finder", "folder"), ("look", "Quick Look", "eye"),
            ("with", "Open With…", "app.badge.checkmark"), ("copyPath", "Copy Path", "link"),
            ("copyName", "Copy Name", "textformat"), ("trash", "Move to Trash", "trash"),
        ]
        return entries.map { id, title, symbol in
            // Move to Trash asks first, as MonocleActions' does, so it is drawn with an ellipsis.
            Action(id: ActionID(rawValue: id), title: title, icon: .symbol(symbol), needsConfirmation: id == "trash",
                   isDestructive: id == "trash") { _ in .keepOpen }
        }
    }, for: [.file, .app])
    return registry
}

/// Renders every SPEC 19 mockup state, and the Instant Send state, in all six themes and, for the
/// System themes, in both panel materials. Written to build/snapshots/ as `lb-*.png`, plus one
/// contact sheet per theme and material (`lb-sheet-*.png`). Nothing is put on screen.
@MainActor
final class LaunchBarSnapshotTests: XCTestCase {
    struct Variant {
        var theme: Theme
        var material: PanelMaterial
        var slug: String
    }

    func variants() -> [Variant] {
        var out: [Variant] = []
        for theme in ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).themes {
            if theme.material?.lowercased() == "glass" {
                out.append(Variant(theme: theme, material: .glass, slug: theme.slug + "-glass"))
                out.append(Variant(theme: theme, material: .vibrancy, slug: theme.slug + "-vibrancy"))
            } else {
                out.append(Variant(theme: theme, material: .standard, slug: theme.slug))
            }
        }
        return out
    }

    static func appIcon() -> CGImage? {
        guard let image = NSImage(contentsOf: packageRoot.appendingPathComponent("Resources/Monocle.icns")) else { return nil }
        return LauncherController.bitmap(of: image, pixels: 80)
    }

    func makeLauncher(_ v: Variant) async -> (LauncherController, IconCache, FakeEngines) {
        let mockup = MockupProvider()
        mockup.items = MockupProvider.standard
        let engines = FakeEngines()
        engines.recent["ebay"] = ["lego technic", "lego castle", "lego botanical"]
        engines.offersFallback = false
        let icons = IconCache(renderer: { icon, px in syntheticIcon(icon, px) })
        let pipeline = QueryPipeline(providers: [mockup, engines], ranker: RecordingRanker())
        let c = LauncherController(theme: v.theme, visibleRows: 9, scale: 2, pipeline: pipeline, actions: mockupFileActions(),
                                   icons: icons, actionHost: RecordingHost(), clock: FixedClock(date: Date(timeIntervalSince1970: 1_800_000_000)),
                                   settleDelay: 0)
        c.panelMaterial = v.material
        c.content.idleIcon = LaunchBarSnapshotTests.appIcon()
        icons.prewarm(mockup.items.map(\.icon) + engines.engines.map { .tile($0.tile) }
                      + ["equal.square", "magnifyingglass", "clock.arrow.circlepath", "arrow.up.forward.app", "folder", "eye",
                         "app.badge.checkmark", "doc.on.doc", "textformat", "trash"].map { ItemIcon.symbol($0) })
        icons.prewarmHeader(mockup.items.map(\.icon) + [LauncherController.noResultsIcon])
        for _ in 0..<600 where icons.pendingCount > 0 { try? await Task.sleep(nanoseconds: 3_000_000) }
        return (c, icons, engines)
    }

    /// Renders after the icons the rows and header asked for have landed.
    func shot(_ c: LauncherController, _ icons: IconCache) async throws -> CGImage {
        for _ in 0..<600 {
            try? await Task.sleep(nanoseconds: 2_000_000)
            if icons.pendingCount == 0 { break }
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
        return try XCTUnwrap(c.content.renderImage())
    }

    func testEveryMockupStateInEveryThemeAndMaterial() async throws {
        let all = variants()
        XCTAssertEqual(all.count, 8, "six themes, the two System ones in both materials")
        for v in all {
            let (c, icons, _) = await makeLauncher(v)
            var shots: [(String, CGImage)] = []
            func take(_ name: String) async throws {
                let image = try await shot(c, icons)
                try writeSnapshot(image, "lb-\(v.slug)-\(name).png")
                shots.append((name, image))
            }
            // 1. Idle: Monocle's icon and its name as the placeholder; no rows.
            try await take("1-idle")
            XCTAssertEqual(c.content.header, .item(HeaderItem(icon: nil, name: LauncherController.idleTitle, isPlaceholder: true)))
            XCTAssertEqual(c.content.bounds.height, 72, "\(v.slug): 8 + 56 + 8")

            // 2. "ch": Chess selected, in the header with "CH" right-aligned.
            c.type("ch")
            try await take("2-apps")
            guard case .item(let chess) = c.content.header else { return XCTFail("\(v.slug): item header expected") }
            XCTAssertEqual(chess.name, "Chess")
            XCTAssertEqual(chess.typed, "ch")
            XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle), Array(repeating: "", count: c.content.list.shownRowCount),
                           "applications show no path")
            XCTAssertEqual(c.content.bounds.height, 8 + 56 + 8 + CGFloat(c.content.list.shownRowCount) * 44 + 8)

            // 3. Files: parent folder names, a browsable folder.
            c.type("report")
            try await take("3-files")
            XCTAssertEqual(c.content.list.shownDetails.map(\.subtitle).prefix(3), ["Taxes 2026", "Garden Shed", ""])
            XCTAssertEqual(c.content.list.shownDetails.map(\.browsable).prefix(3), [false, false, true])

            // 4. Maths: the header is a field.
            c.type("12*7+3")
            try await take("4-maths")
            XCTAssertEqual(c.content.header, .field)
            XCTAssertEqual(c.content.list.shownDetails.first?.subtitle, "12 × 7 + 3")

            // 5. The eBay scope with its token.
            c.type("ebay lego")
            try await take("5-engine")
            XCTAssertEqual(c.content.header, .field)
            XCTAssertEqual(c.scope?.token.title, "eBay")
            c.handle(.escape)

            // 6. Nothing found: "No Results" in the header, no rows.
            c.type("xqzv")
            try await take("6-no-results")
            XCTAssertEqual(c.content.list.shownRowCount, 0)
            guard case .item(let none) = c.content.header else { return XCTFail("\(v.slug): item header expected") }
            XCTAssertEqual(none.name, LauncherController.noResultsTitle)
            XCTAssertEqual(c.content.bounds.height, 72)

            // 7. Tab on a file: its actions; the header keeps the file.
            c.type("report")
            c.handle(.tab)
            try await take("7-actions")
            XCTAssertEqual(c.mode, .actions)
            guard case .item(let report) = c.content.header else { return XCTFail("\(v.slug): item header expected") }
            XCTAssertEqual(report.name, "Report.pdf")
            c.handle(.escape)
            c.handle(.escape)

            // 8. Instant Send: the subject in the header with the Send badge; typing finds targets.
            c.present(subject: LauncherSubject(item: MockupProvider.file("Report.pdf", in: "Taxes 2026"), title: "Report.pdf"))
            try await take("8-send")
            c.type("p")
            try await take("9-send-typed")
            guard case .item(let send) = c.content.header else { return XCTFail("\(v.slug): item header expected") }
            XCTAssertTrue(send.sends)
            XCTAssertEqual(send.name, "Report.pdf")

            try writeSnapshot(try XCTUnwrap(contactSheet(shots, dark: v.theme.isDark)), "lb-sheet-\(v.slug).png")
        }
    }

    /// The states one under another, two columns, on a neutral ground.
    func contactSheet(_ shots: [(String, CGImage)], dark: Bool) -> CGImage? {
        let gap = 48, cols = 2
        let w = shots.map(\.1.width).max() ?? 0
        var colHeights = [Int](repeating: gap, count: cols)
        var placed: [(CGImage, Int, Int)] = []
        for (_, image) in shots {
            let c = colHeights[0] <= colHeights[1] ? 0 : 1
            placed.append((image, gap + c * (w + gap), colHeights[c]))
            colHeights[c] += image.height + gap
        }
        let width = cols * w + (cols + 1) * gap, height = colHeights.max() ?? gap
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(dark ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.09, alpha: 1) : CGColor(srgbRed: 0.8, green: 0.83, blue: 0.88, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (image, x, y) in placed {
            ctx.draw(image, in: CGRect(x: x, y: height - y - image.height, width: image.width, height: image.height))
        }
        return ctx.makeImage()
    }
}
