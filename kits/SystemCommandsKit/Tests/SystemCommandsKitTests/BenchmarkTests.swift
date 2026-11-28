import Foundation
import Testing
@testable import SystemCommandsKit

/// Measures and prints; asserts only correctness, never a time threshold.
@Suite(.serialized) struct BenchmarkTests {
    private func measure(_ label: String, iterations: Int, opsPerIteration: Int = 1, _ body: () -> Int) {
        var sink = 0
        for _ in 0..<(iterations / 10) { sink &+= body() }  // warm-up
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for _ in 0..<iterations { sink &+= body() }
        }
        let nanos = Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9
        #if DEBUG
        let mode = "debug"
        #else
        let mode = "release"
        #endif
        print(String(format: "BENCH [%@] %@: %.0f ns/op over %d iterations (sink %d)",
                     mode, label, nanos / Double(iterations * opsPerIteration), iterations, sink))
    }

    @Test func searchPerKeystroke() {
        let catalogue = SystemCommandCatalogue.standard
        let queries = ["r", "re", "res", "rest", "restart", "sleep", "dark", "toggle hidden", "zzzz", "Lock Screen"]
        var hits = 0
        for query in queries { hits += catalogue.search(query).count }
        #expect(hits > 0)
        measure("search, 10 mixed ASCII queries (per query)", iterations: 5_000, opsPerIteration: queries.count) {
            var count = 0
            for query in queries { count &+= catalogue.search(query).count }
            return count
        }
        measure("search, miss 'zzzz'", iterations: 20_000) { catalogue.search("zzzz").count }
        measure("search, non-ASCII 'Rébòot'", iterations: 20_000) { catalogue.search("Rébòot").count }
    }

    @Test func filterPerPanelShow() {
        let catalogue = SystemCommandCatalogue.standard
        let settings = SystemCommandSettings(disabledIDs: [.restartDock, .mute])
        let availability = SystemAvailability(unsatisfied: [.ejectableVolumeMounted])
        #expect(catalogue.filtered(settings: settings, availability: availability).commands.count == 13)
        measure("filtered(settings:availability:) rebuild", iterations: 5_000) {
            catalogue.filtered(settings: settings, availability: availability).commands.count
        }
    }
}
