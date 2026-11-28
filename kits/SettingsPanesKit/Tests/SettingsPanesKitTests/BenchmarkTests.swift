import Foundation
import Testing
@testable import SettingsPanesKit

/// Measurements only: printed, with generous sanity bounds so a loaded
/// machine does not fail the suite.
@Suite(.serialized) struct BenchmarkTests {
    @Test func searchCostPerQuery() {
        let catalog = SettingsPaneCatalog.bundled
        let queries = ["b", "bl", "blu", "bluetooth", "wifi", "privacy", "login items", "full disk access",
                       "software update", "s", "e", "zzzz", "priv sec", "screen recording", "énergie",
                       "bluetooth settings", "privacy and security", "bltth"]
        var sink = 0
        for query in queries { sink += catalog.search(query).count }  // warm up
        let rounds = 200
        let clock = ContinuousClock()
        var worst = Duration.zero
        var total = Duration.zero
        for query in queries {
            let elapsed = clock.measure {
                for _ in 0..<rounds { sink += catalog.search(query).count }
            }
            total += elapsed
            let per = elapsed / rounds
            if per > worst { worst = per }
            print("[SettingsPanesKit] search(\"\(query)\"): \(per) per call")
        }
        let mean = total / (rounds * queries.count)
        print("[SettingsPanesKit] search mean \(mean), worst query \(worst), \(catalog.destinations.count) destinations (debug builds are several times slower than release)")
        #expect(sink > 0)
        #expect(mean < .milliseconds(20))
    }

    @Test func catalogueBuildCost() {
        let table = BundledTable.destinations()
        let clock = ContinuousClock()
        var count = 0
        let rounds = 50
        let elapsed = clock.measure {
            for _ in 0..<rounds { count += SettingsPaneCatalog(destinations: table).destinations.count }
        }
        let tableElapsed = clock.measure {
            for _ in 0..<rounds { count += BundledTable.destinations().count }
        }
        print("[SettingsPanesKit] index build: \(elapsed / rounds); table construction: \(tableElapsed / rounds)")
        #expect(count > 0)
        #expect(elapsed / rounds < .milliseconds(100))
    }
}
