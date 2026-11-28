import AppKit
import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleUI

/// What one keystroke costs in the launcher itself, from the text change to the drawn rows and
/// header: `LauncherController.type` runs the query, builds the row models, updates the header,
/// draws every changed layer and commits, exactly what `controlTextDidChange` does on a real key.
/// Also the cost of an arrow key (selection moves, the header follows it). Printed, with only a
/// loose ceiling asserted (a debug build is far slower than a release one):
///
///     swift test -c release -Xswiftc -enable-testing --filter KeystrokeUICostTests
@MainActor
final class KeystrokeUICostTests: XCTestCase {
    static let typed = ["safari", "sesame", "stanza", "sketch pad", "whatsapp", "zzqq"]

    private func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
    private func p99(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[min(s.count - 1, s.count * 99 / 100)] }

    func testKeystrokeAndArrowCostInTheLauncher() async throws {
        try await measure(themeNamed: "System Light", label: "")
        try await measure(themeNamed: "System Light", label: " [System Light, vibrancy]", material: .vibrancy)
        try await measure(themeNamed: "Claude Dark", label: " [Claude Dark]")
        // As the app runs since wave 5: ask mode's hand-off wired and MonocleAI's keywords declared
        // (the ASK HOOK lines in textChanged and rowModels do their work on every key).
        try await measure(themeNamed: "System Light", label: " [System Light, vibrancy, ask wired]", material: .vibrancy, ask: true)
    }

    /// MonocleAI's ask keywords and no rows: what `AskMode.interceptText` looks up on a key with a space.
    final class AskKeywordsOnly: Provider {
        let id: ProviderID = AskAssistant.providerID
        let keywords = ["ask", "claude", "gemini"].map {
            ProviderKeyword(prefix: $0, requiresSpace: true, exclusive: false, title: "Ask")
        }
        func query(_ query: Query, into results: inout [Candidate]) {}
        func item(for id: ItemID) -> Item? { nil }
    }

    func measure(themeNamed name: String, label: String, material: PanelMaterial = .standard, ask: Bool = false) async throws {
        let theme = try XCTUnwrap(ThemeStore(shippedDirectory: shippedThemes, userDirectory: nil).find(name))
        let rig = Rig(theme: theme, extraProviders: ask ? [AskKeywordsOnly()] : [])
        rig.controller.panelMaterial = material
        await rig.warmIcons(self)
        var storage: StorageRoot?
        if ask {
            // After the sample icons are counted: the hand-off prewarms the assistants' own icons.
            let root = TemporaryStorage.make("monocle-ui-cost")
            storage = root
            rig.controller.ask.handoff = FakeAskHandoff(recents: AskRecentsStore(file: AskRecentsStore.file(in: root)))
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        defer { if let storage { TemporaryStorage.remove(storage) } }
        let c = rig.controller
        var keys: [String] = []
        for word in Self.typed { for n in 1...word.count { keys.append(String(word.prefix(n))) } }
        #if DEBUG
        let rounds = 20
        #else
        let rounds = 200
        #endif
        var typing: [Double] = [], arrows: [Double] = []
        for round in 0..<(rounds + 5) {
            for key in keys {
                let t0 = CACurrentMediaTime()
                c.type(key)
                let t1 = CACurrentMediaTime()
                if round >= 5 { typing.append((t1 - t0) * 1e6) }
            }
            // Arrows where there are many rows ("s" finds most of the sample names): every press
            // moves the selection, so each one redraws two rows (and, after SPEC 19, the header).
            c.type("s")
            for i in 0..<16 {
                let t0 = CACurrentMediaTime()
                c.handle(i < 8 ? .down : .up)
                let t1 = CACurrentMediaTime()
                if round >= 5 { arrows.append((t1 - t0) * 1e6) }
            }
            c.reset()
        }
        print(String(format: "UI KEYSTROKE COST\(label) (%d keys x %d rounds): type median %.1f µs, p99 %.1f µs; arrow median %.1f µs, p99 %.1f µs",
                     keys.count, rounds, median(typing), p99(typing), median(arrows), p99(arrows)))
        XCTAssertLessThan(median(typing), 20_000, "a keystroke in the launcher takes far too long")
    }
}
