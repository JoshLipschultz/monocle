import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

final class RenderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(ItemIcon, Int, Bool)] = []
    func note(_ icon: ItemIcon, _ px: Int) {
        lock.lock(); _calls.append((icon, px, Thread.isMainThread)); lock.unlock()
    }
    var calls: [(ItemIcon, Int, Bool)] { lock.lock(); defer { lock.unlock() }; return _calls }
}

@MainActor
final class IconCacheTests: XCTestCase {
    func wait(_ cache: IconCache) async {
        for _ in 0..<400 where cache.pendingCount > 0 { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    func testIconsNeverRenderOnTheCallingPathAndAreCachedByPathAndSize() async {
        let log = RenderLog()
        let cache = IconCache(pixelSize: 80, renderer: { icon, px in
            log.note(icon, px)
            if case .fileIcon(let path) = icon, path.contains("broken") { return nil }
            return syntheticIcon(icon, px)
        })
        var updates = 0
        cache.onUpdate = { updates += 1 }
        let a = ItemIcon.fileIcon(path: "/fixture/A.app"), b = ItemIcon.fileIcon(path: "/fixture/B.app")

        // A miss returns nil at once (the row shows the placeholder) and queues the render.
        XCTAssertNil(cache.image(for: a))
        XCTAssertNil(cache.image(for: a), "asking again does not queue it twice")
        XCTAssertNil(cache.image(for: .none))
        XCTAssertTrue(log.calls.isEmpty || log.calls.allSatisfy { !$0.2 }, "rendered on the main thread")
        await wait(cache)
        XCTAssertEqual(log.calls.count, 1)
        XCTAssertFalse(log.calls[0].2, "the renderer ran on the main thread")
        XCTAssertEqual(log.calls[0].1, 80)
        XCTAssertEqual(updates, 1)
        let image = cache.image(for: a)
        XCTAssertNotNil(image)
        XCTAssertEqual(image?.width, 80)
        XCTAssertTrue(cache.image(for: a) === image, "served from the cache")
        XCTAssertEqual(log.calls.count, 1)

        // Prewarm renders in the background; a failed icon is not retried on every keystroke.
        cache.prewarm([a, b, .fileIcon(path: "/fixture/broken.app"), .symbol("folder"), .none])
        await wait(cache)
        XCTAssertEqual(log.calls.count, 4)
        XCTAssertEqual(cache.cachedCount, 3)
        XCTAssertNil(cache.image(for: .fileIcon(path: "/fixture/broken.app")))
        await wait(cache)
        XCTAssertEqual(log.calls.count, 4)
        XCTAssertTrue(ItemIcon.symbol("folder").isTemplate)
        XCTAssertFalse(a.isTemplate)

        // Another size (theme or display change): a separate cache entry, rendered again at that size.
        cache.setPixelSize(72)
        XCTAssertEqual(cache.pixelSize, 72)
        await wait(cache)
        XCTAssertEqual(cache.image(for: a)?.width, 72)
        XCTAssertEqual(cache.image(for: b)?.width, 72)
        XCTAssertTrue(log.calls.contains { $0.0 == a && $0.1 == 72 })
        XCTAssertTrue(log.calls.allSatisfy { !$0.2 })
    }

    func testRowsShowThePlaceholderUntilTheIconArrives() async {
        let rig = Rig(theme: .fallback)
        let c = rig.controller
        c.type("slack")
        XCTAssertEqual(c.content.list.shownRowCount, 1)
        let before = Bitmap(c.content.renderImage()!)
        await wait(rig.icons)
        let after = Bitmap(c.content.renderImage()!)
        // The icon square changed once the bitmap landed; the controller redrew by itself.
        let theme = Theme.fallback
        let x = Int((theme.window.paddingH + theme.row.paddingH + theme.row.iconSize / 2) * 2)
        let y = Int((CGFloat(theme.window.paddingV) + c.content.searchHeight + CGFloat(theme.search.spacing) + CGFloat(theme.row.height) * 0.3) * 2)
        XCTAssertNotEqual(before.pixel(x, y), after.pixel(x, y))
    }
}

@MainActor
final class StatusMenuAndHotkeyTests: XCTestCase {
    func testMenuStructureAndCommands() {
        var log: [String] = []
        let controller = StatusMenuController {
            StatusMenuModel(launcherShortcut: KeyNames.menuKeyEquivalent(.optionSpace, keyName: KeyNames.usANSI),
                            themeNames: ["Claude Dark", "Claude Light", "Monocle"], currentTheme: "Claude Light",
                            moduleCommands: ["Clear Clipboard History"], problems: ["visibleRowCount: 400 is outside 3...20; using 20"])
        }
        controller.onPickTheme = { log.append("theme \($0)") }
        controller.onSettings = { log.append("settings") }
        controller.onReindex = { log.append("reindex") }
        controller.onShowTimingSummary = { log.append("timing") }
        controller.onModuleCommand = { log.append("module \($0)") }
        controller.onAbout = { log.append("about") }
        controller.onQuit = { log.append("quit") }
        // A plain NSMenu: the status bar is never touched.
        let menu = NSMenu()
        controller.populate(menu)
        let titles = menu.items.map { $0.isSeparatorItem ? "-" : $0.title }
        // P12, the order of Apple's status menus: About first, Quit last; a problem is one disabled
        // line under Show Launcher; nothing about press counts. The timing summary shares Rescan's
        // place while Option is held.
        XCTAssertEqual(titles, ["About Monocle", "-", "Show Launcher", "visibleRowCount: 400 is outside 3...20; using 20", "-",
                                "Clear Clipboard History", "-", "Theme", "Settings…", "Rescan Apps and Files", "Show Timing Summary",
                                "-", "Quit Monocle"])
        func item(_ title: String) -> NSMenuItem { menu.items.first { $0.title == title }! }
        XCTAssertTrue(item("Show Launcher").isEnabled)
        XCTAssertEqual(item("Show Launcher").keyEquivalent, " ")
        XCTAssertEqual(item("Show Launcher").keyEquivalentModifierMask, [.option])
        XCTAssertFalse(menu.items[3].isEnabled)
        XCTAssertFalse(item("Rescan Apps and Files").isAlternate)
        XCTAssertTrue(item("Show Timing Summary").isAlternate)
        XCTAssertEqual(item("Show Timing Summary").keyEquivalentModifierMask, [.option])
        XCTAssertEqual(item("Settings…").keyEquivalent, ",")
        XCTAssertEqual(item("Quit Monocle").keyEquivalent, "q")
        XCTAssertEqual(item("Quit Monocle").keyEquivalentModifierMask, [.command])
        let themes = item("Theme").submenu!
        XCTAssertEqual(themes.items.map(\.title), ["Claude Dark", "Claude Light", "Monocle"])
        XCTAssertEqual(themes.items.map(\.state), [.off, .on, .off])

        func press(_ item: NSMenuItem) { _ = (item.target as? NSObject)?.perform(item.action, with: item) }
        press(themes.items[2])
        for title in ["Settings…", "Rescan Apps and Files", "Show Timing Summary", "Clear Clipboard History", "About Monocle", "Quit Monocle"] {
            press(item(title))
        }
        XCTAssertEqual(log, ["theme Monocle", "settings", "reindex", "timing", "module 0", "about", "quit"])

        // Rebuilt on every open, never duplicated.
        controller.menuNeedsUpdate(menu)
        XCTAssertEqual(menu.items.count, titles.count)
    }

    /// Values only: nothing here registers a hotkey (the prototype is holding Option-Space while tests run).
    func testHotkeyStatusValues() {
        XCTAssertEqual(HotkeyCenter.statusLine(active: nil, pressCount: 0), "No hotkey registered: use Show Launcher")
        XCTAssertEqual(HotkeyCenter.statusLine(active: .optionSpace, pressCount: 0),
                       "Option-Space has not arrived yet: another app may hold it")
        XCTAssertEqual(HotkeyCenter.statusLine(active: .optionSpace, pressCount: 1), "Option-Space received 1 time")
        XCTAssertEqual(HotkeyCenter.statusLine(active: .optionCommandSpace, pressCount: 12), "Option-Command-Space received 12 times")

        let ok = HotkeyCenter.Registration(requested: .optionSpace, requestedStatus: 0, active: .optionSpace)
        XCTAssertEqual(ok.summary, "requested Option-Space: OSStatus 0; active: Option-Space (registered; delivery is unknown until a press arrives)")
        XCTAssertFalse(ok.usedFallback)
        let fell = HotkeyCenter.Registration(requested: .optionSpace, requestedStatus: -9878, fallback: .optionCommandSpace,
                                             fallbackStatus: 0, active: .optionCommandSpace, systemConflict: "enabled entry (code 49, modifiers 2304)")
        XCTAssertTrue(fell.usedFallback)
        XCTAssertTrue(fell.summary.contains("fell back to Option-Command-Space: OSStatus 0"))
        XCTAssertTrue(fell.summary.contains("a system shortcut uses the same chord"))
        let none = HotkeyCenter.Registration(requested: .optionSpace, requestedStatus: -9878, fallback: .optionCommandSpace, fallbackStatus: -9878)
        XCTAssertTrue(none.summary.hasSuffix("active: none"))

        let center = HotkeyCenter()
        XCTAssertNil(center.activeChord)
        XCTAssertEqual(center.pressCount, 0)
        XCTAssertEqual(center.statusLine, "No hotkey registered: use Show Launcher")
        XCTAssertNotEqual(InstanceGuard.portName, "dev.monocle.prototype.instance", "must not collide with the running prototype")
    }
}
