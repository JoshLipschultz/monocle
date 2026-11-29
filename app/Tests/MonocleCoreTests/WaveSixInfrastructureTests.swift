import XCTest
@testable import MonocleCore

/// Stream E's two small additions to the core (SPEC 24): `Settings.lastSeenWhatsNew` for the
/// What's New line, and the timing log's occurrence counters for first-keystroke safety.
@MainActor
final class WaveSixInfrastructureTests: XCTestCase {
    func testLastSeenWhatsNewIsWrittenOnlyOnceSetAndReadBack() throws {
        let storage = StorageRoot(url: makeTempDir())
        let store = SettingsStore(storage: storage)
        XCTAssertNil(store.settings.lastSeenWhatsNew)
        store.save()
        XCTAssertFalse(try String(contentsOf: storage.settingsFile, encoding: .utf8).contains("lastSeenWhatsNew"),
                       "a file that never had it is not rewritten with it")
        store.update { $0.lastSeenWhatsNew = "9f2c4e1a0b3d5c7e" }
        XCTAssertEqual(SettingsStore(storage: storage).settings.lastSeenWhatsNew, "9f2c4e1a0b3d5c7e")
        XCTAssertNil(SettingsStore(storage: storage).settings.unknownKeys["lastSeenWhatsNew"], "a known key")
        var other = store.settings
        other.lastSeenWhatsNew = "other"
        XCTAssertNotEqual(other, store.settings)
    }

    func testABadLastSeenWhatsNewIsAProblemAndTheDefault() throws {
        let s = try XCTUnwrap(SettingsStore.parse(Data(#"{"lastSeenWhatsNew": 7}"#.utf8)))
        XCTAssertNil(s.lastSeenWhatsNew)
        XCTAssertTrue(s.problems.contains { $0.hasPrefix("lastSeenWhatsNew:") })
    }

    func testCountsAreKeptApartFromTheTimingsAndAddedUpOnDisk() throws {
        let log = TimingLog(file: makeTempDir().appendingPathComponent("timing.jsonl"))
        let recorder = LatencyRecorder(log: log)
        recorder.record(kind: "key", ms: ["total": 3])
        recorder.count("firstKeyRewritten")
        recorder.count("firstKeyRewritten")
        recorder.count("typeAheadReplayed", by: 3)
        XCTAssertEqual(recorder.counts, ["firstKeyRewritten": 2, "typeAheadReplayed": 3])
        XCTAssertEqual(recorder.allSamples.count, 1, "a count is not a timing sample")
        log.flushNow()

        let onDisk = TimingLog.load(file: log.file)
        XCTAssertEqual(TimingReport.counts(onDisk), ["firstKeyRewritten": 2, "typeAheadReplayed": 3])
        XCTAssertNil(TimingReport.stats(onDisk)["count.firstKeyRewritten"], "no percentiles of counts")
        let report = TimingReport.summarize(onDisk, source: "test")
        XCTAssertTrue(report.contains("count.firstKeyRewritten: 2"))
        XCTAssertTrue(report.contains("count.typeAheadReplayed: 3"))
        XCTAssertTrue(report.contains("1 samples"), "the header counts timings only")
        XCTAssertTrue(recorder.summary().contains("count.typeAheadReplayed: 3"))
    }
}
