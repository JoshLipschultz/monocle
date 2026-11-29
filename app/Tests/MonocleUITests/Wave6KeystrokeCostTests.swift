import AppKit
import XCTest
import MonocleCore
@testable import MonocleUI

/// What wave 6's panel state adds to a keystroke that finds something (SPEC 14; design/WAVE6.md,
/// helpful-no-results and hand-assigned-abbreviations): the abbreviation lookup with 200 of
/// them, the no-match check, the maths gate, recent items and kept input switched on, against
/// the same launcher with none of them. Both type the same keys through
/// `LauncherController.type`, round by round in turn so that drift in the machine's load falls
/// on both alike. Printed; the bound asserted is 2% of a keystroke plus a small floor for timer
/// noise in a debug build:
///
///     swift test -c release -Xswiftc -enable-testing --filter Wave6KeystrokeCostTests
@MainActor
final class Wave6KeystrokeCostTests: XCTestCase {
    /// Words that find sample rows at every length.
    static let typed = ["safari", "sesame", "stanza", "sketch pad", "whatsapp"]
    /// The absolute part of the bound, in µs: the scheduling jitter of one sample in a debug build.
    static let floorMicroseconds = 4.0

    private func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }

    /// A launcher with every wave 6 feature that touches a keystroke switched on.
    private func featured() -> Rig {
        let rig = Rig(theme: .fallback)
        let store = AbbreviationStore(file: nil)
        for i in 0..<200 {
            // Abbreviation-like texts none of the typed keys is ("q0", "kq12", …).
            let item = Item(id: ItemID(provider: "sample", key: "abbr\(i)"), kind: .app, title: "Item \(i)")
            store.set((i.isMultiple(of: 2) ? "q" : "kq") + String(i), for: item)
        }
        rig.controller.pipeline.abbreviations = store
        rig.controller.pipeline.readsAsMaths = { $0.contains("+") }
        rig.controller.showsRecentItems = true
        rig.controller.keepInput = .thirtySeconds
        return rig
    }

    func testWaveSixAddsNoMeasurableCostToAKeystrokeWithResults() {
        let base = Rig(theme: .fallback)
        let rich = featured()
        var keys: [String] = []
        for word in Self.typed { for n in 1...word.count { keys.append(String(word.prefix(n))) } }
        for key in keys {
            base.controller.type(key)
            rich.controller.type(key)
            XCTAssertFalse(rich.controller.pipeline.findsNothingReal, "\(key) finds rows")
            XCTAssertEqual(base.controller.results.map(\.item.id), rich.controller.results.map(\.item.id), key)
        }
        #if DEBUG
        let rounds = 60
        #else
        let rounds = 300
        #endif
        var baseTimes: [Double] = [], richTimes: [Double] = []
        func run(_ rig: Rig, into times: inout [Double], recording: Bool) {
            let c = rig.controller
            for key in keys {
                let t0 = CACurrentMediaTime()
                c.type(key)
                let t1 = CACurrentMediaTime()
                if recording { times.append((t1 - t0) * 1e6) }
            }
            c.type("")
        }
        for round in 0..<(rounds + 5) {
            let recording = round >= 5
            if round.isMultiple(of: 2) {
                run(base, into: &baseTimes, recording: recording)
                run(rich, into: &richTimes, recording: recording)
            } else {
                run(rich, into: &richTimes, recording: recording)
                run(base, into: &baseTimes, recording: recording)
            }
        }
        let b = median(baseTimes), r = median(richTimes)
        print(String(format: "WAVE 6 KEYSTROKE COST (%d keys x %d rounds): without %.1f µs, with %.1f µs median (%+.1f%%)",
                     keys.count, rounds, b, r, (r / b - 1) * 100))
        XCTAssertLessThanOrEqual(r, b * 1.02 + Self.floorMicroseconds, "wave 6 made a keystroke with results slower")
    }
}
