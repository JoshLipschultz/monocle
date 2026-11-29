import XCTest
@testable import MonocleCore

@MainActor
final class SettingsTests: XCTestCase {
    func testHotkeyValidation() {
        XCTAssertEqual(try? HotkeyChord.validated(keyCode: 49, modifiers: 2048).get(), .optionSpace)
        XCTAssertEqual(HotkeyChord.optionSpace.description, "Option-Space")
        XCTAssertEqual(try? HotkeyChord.validated(keyCode: 0, modifiers: 256 + 512 + 4096).get().description, "Control-Shift-Command-key 0")
        // A negative value used to trap at launch; a zero mask would have taken a bare key from every app.
        XCTAssertEqual(HotkeyChord.validated(keyCode: -1, modifiers: 2048), .failure(.keyCodeOutOfRange(-1)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 128, modifiers: 2048), .failure(.keyCodeOutOfRange(128)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: -2048), .failure(.unknownModifierBits(-2048)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: 1), .failure(.unknownModifierBits(1)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: 0), .failure(.noPrimaryModifier(0)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: 512), .failure(.noPrimaryModifier(512)))
        XCTAssertEqual(HotkeyChord.validated(keyCode: 49, modifiers: Int.max), .failure(.unknownModifierBits(Int.max)))
    }

    func testRoundTripThroughAnInjectedStorageRoot() throws {
        let storage = StorageRoot(url: makeTempDir())
        let store = SettingsStore(storage: storage)
        XCTAssertEqual(store.settings, Settings())
        XCTAssertEqual(store.settings.visibleRowCount, 9)
        XCTAssertEqual(store.settings.hotkey, .optionSpace)
        XCTAssertEqual(store.settings.indexedFolders, ["~/Desktop", "~/Documents", "~/Downloads"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: storage.settingsFile.path), "reading must not write")

        var seen: [(String, String)] = []
        let token = store.observe { old, new in seen.append((old.themeName, new.themeName)) }
        XCTAssertTrue(store.update {
            $0.themeName = "Claude Light"
            $0.visibleRowCount = 12
            $0.hotkey = try! HotkeyChord.validated(keyCode: 49, modifiers: 2048 + 256).get()
            $0.indexedFolders.append("~/Pictures")
            $0.exclusions.folderNames.append("vendor")
        })
        XCTAssertEqual(seen.map(\.1), ["Claude Light"])
        XCTAssertTrue(store.update { _ in }, "an unchanged update saves and stays quiet")
        XCTAssertEqual(seen.count, 1)

        let reread = SettingsStore(storage: storage)
        XCTAssertEqual(reread.settings, store.settings)
        XCTAssertEqual(reread.settings.themeName, "Claude Light")
        XCTAssertEqual(reread.settings.visibleRowCount, 12)
        XCTAssertEqual(reread.settings.hotkey.description, "Option-Command-Space")
        XCTAssertEqual(reread.settings.expandedIndexedFolders(home: "/Users/x").last, "/Users/x/Pictures")
        XCTAssertTrue(reread.settings.exclusions.folderNames.contains("vendor"))
        XCTAssertTrue(reread.settings.problems.isEmpty)

        token.cancel()
        store.update { $0.themeName = "Monocle" }
        XCTAssertEqual(seen.count, 1)
    }

    func testDecodingIsTolerant() throws {
        func load(_ json: String) -> Settings {
            let storage = StorageRoot(url: makeTempDir())
            try! storage.write(Data(json.utf8), to: storage.settingsFile)
            return SettingsStore(storage: storage).settings
        }
        // A file from an older build: unknown keys are ignored, missing ones take defaults.
        let old = load(#"{"themeName":"Monocle","someFutureKey":true}"#)
        XCTAssertEqual(old.themeName, "Monocle")
        XCTAssertEqual(old.visibleRowCount, 9)
        XCTAssertTrue(old.problems.isEmpty)
        // Bad values fall back one by one, with a reason, and never trap.
        let bad = load(#"{"hotkey":{"keyCode":-5,"modifiers":0},"visibleRowCount":400,"themeName":7,"indexedFolders":["~/Work"]}"#)
        XCTAssertEqual(bad.hotkey, .optionSpace)
        XCTAssertEqual(bad.visibleRowCount, 20)
        XCTAssertEqual(bad.themeName, "System")
        XCTAssertEqual(bad.indexedFolders, ["~/Work"])
        XCTAssertEqual(bad.problems.count, 3)
        XCTAssertTrue(bad.problems.contains { $0.hasPrefix("hotkey:") && $0.contains("-5") })
        let shiftOnly = load(#"{"hotkey":{"keyCode":49,"modifiers":512}}"#)
        XCTAssertEqual(shiftOnly.hotkey, .optionSpace)
        XCTAssertEqual(shiftOnly.problems.count, 1)
        XCTAssertEqual(load("not json at all").problems.count, 1)
        XCTAssertEqual(load("not json at all").themeName, "System")
        var s = Settings()
        s.visibleRowCount = -3
        XCTAssertEqual(s.visibleRowCount, 3)
    }

    func testStorageRootLayout() {
        let root = StorageRoot(url: URL(fileURLWithPath: "/x/Monocle"))
        XCTAssertEqual(root.settingsFile.path, "/x/Monocle/settings.json")
        XCTAssertEqual(root.themesDirectory.path, "/x/Monocle/Themes")
        XCTAssertEqual(root.timingLog.path, "/x/Monocle/Logs/timing.jsonl")
        XCTAssertEqual(root.moduleDirectory("Learning").path, "/x/Monocle/Modules/Learning")
        XCTAssertTrue(StorageRoot.default.url.path.hasSuffix("/Library/Application Support/Monocle"))
    }

    /// The wave-4 options (SPEC 18-20): typed, defaulted, written only once set, and read back.
    func testPanelMaterialRowShortcutsAndInstantSendText() throws {
        let fresh = Settings()
        XCTAssertEqual(fresh.panelMaterial, .vibrancy)
        XCTAssertFalse(fresh.showRowShortcuts)
        XCTAssertFalse(fresh.instantSendText)
        let untouched = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any]
        for key in ["panelMaterial", "showRowShortcuts", "instantSendText"] { XCTAssertNil(untouched?[key], key) }

        var set = fresh
        set.panelMaterial = .vibrancy
        set.showRowShortcuts = true
        set.instantSendText = false                    // explicitly: written, though it is the default
        XCTAssertNotEqual(set, fresh, "observers hear of the change")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(set)) as? [String: Any])
        XCTAssertEqual(json["panelMaterial"] as? String, "vibrancy")
        XCTAssertEqual(json["showRowShortcuts"] as? Bool, true)
        XCTAssertEqual(json["instantSendText"] as? Bool, false)
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(set))
        XCTAssertEqual(back, set)
        XCTAssertTrue(back.unknownKeys.isEmpty, "known keys, not carried along")

        // Any case reads; a bad value is the default with a problem line; other keys still round-trip.
        let odd = try JSONDecoder().decode(Settings.self, from: Data(#"{"panelMaterial": "Vibrancy", "showRowShortcuts": "yes", "x": 1}"#.utf8))
        XCTAssertEqual(odd.panelMaterial, .vibrancy)
        XCTAssertFalse(odd.showRowShortcuts)
        XCTAssertEqual(odd.problems.count, 1, "\(odd.problems)")
        XCTAssertEqual(odd.unknownKeys["x"], .number(1))
        let frosted = try JSONDecoder().decode(Settings.self, from: Data(#"{"panelMaterial": "frosted"}"#.utf8))
        XCTAssertEqual(frosted.panelMaterial, .vibrancy)
        XCTAssertEqual(frosted.problems.count, 1)
    }

    /// Wave 6 (SPEC 24): keep what you typed, the recent items, Instant Send's remembered denial.
    func testKeepInputRecentItemsAndTheFinderDenial() throws {
        let fresh = Settings()
        XCTAssertEqual(fresh.keepInput, .thirtySeconds)
        XCTAssertTrue(fresh.showRecentItems)
        XCTAssertNil(fresh.instantSend.lastFinderDenial)
        let untouched = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any]
        for key in ["keepInput", "showRecentItems", "instantSend"] { XCTAssertNil(untouched?[key], key) }
        XCTAssertEqual(KeepInputSetting.allCases.map(\.window), [0, 30, 120, nil])

        var set = fresh
        set.keepInput = .always
        XCTAssertNotEqual(set, fresh)
        set.showRecentItems = false
        set.instantSend.lastFinderDenial = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertNotEqual(set.instantSend, fresh.instantSend, "observers hear of the change")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(set)) as? [String: Any])
        XCTAssertEqual(json["keepInput"] as? String, "always")
        XCTAssertEqual(json["showRecentItems"] as? Bool, false)
        XCTAssertNotNil(json["instantSend"])
        let back = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(set))
        XCTAssertEqual(back, set)
        XCTAssertEqual(back.instantSend.lastFinderDenial, Date(timeIntervalSince1970: 1_800_000_000))

        let odd = try JSONDecoder().decode(Settings.self, from: Data(#"{"keepInput": "forever"}"#.utf8))
        XCTAssertEqual(odd.keepInput, .thirtySeconds)
        XCTAssertEqual(odd.problems.count, 1)
    }
}

@MainActor
final class TimingTests: XCTestCase {
    func testPercentilesAreNearestRank() {
        let s = IntervalStats((1...200).map(Double.init))!
        XCTAssertEqual(s.n, 200)
        XCTAssertEqual(s.p50, 100)
        XCTAssertEqual(s.p90, 180)
        XCTAssertEqual(s.p99, 198)
        XCTAssertEqual(s.max, 200)
        XCTAssertNil(IntervalStats([]))
        XCTAssertEqual(IntervalStats([7])!.p99, 7)
    }

    func testRecorderWritesJSONLinesAndTheReportReadsThemBack() throws {
        let storage = StorageRoot(url: makeTempDir())
        let log = TimingLog(file: storage.timingLog)
        let recorder = LatencyRecorder(log: log, clock: FixedClock(date: Date(timeIntervalSince1970: 100)))
        for i in 0..<250 {
            recorder.record(kind: "key", ms: ["engine": 0.2, "total": i < 240 ? 3.0 : 9.5, "rows": 0.4],
                            queryLength: 2, resultCount: 50)
        }
        recorder.record(kind: "show", ms: ["handler_to_commit": 5, "handler_to_ordered_front": 4])
        log.flushNow()

        let text = try String(contentsOf: storage.timingLog, encoding: .utf8)
        let lines = text.split(separator: "\n")
        XCTAssertEqual(lines.count, 251)
        let first = try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any]
        XCTAssertEqual(first?["kind"] as? String, "key")
        XCTAssertEqual((first?["ms"] as? [String: Double])?["engine"], 0.2)

        // A torn or foreign line is skipped, not fatal.
        let handle = try FileHandle(forWritingTo: storage.timingLog)
        _ = try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"kind\": tru\n".utf8))
        try handle.close()
        let loaded = TimingLog.load(file: storage.timingLog)
        XCTAssertEqual(loaded.count, 251)
        XCTAssertEqual(loaded, recorder.allSamples.sorted { $0.kind < $1.kind })

        let report = TimingReport.report(storage: storage)
        XCTAssertTrue(report.contains("251 samples"))
        let total = report.split(separator: "\n").first { $0.hasPrefix("key.total") }.map(String.init) ?? ""
        XCTAssertTrue(total.contains("3.00") && total.contains("9.50"), total)
        XCTAssertTrue(total.contains("4/8 MISSED"), "p99 of 9.5 ms misses the 8 ms target: \(total)")
        let engine = report.split(separator: "\n").first { $0.hasPrefix("key.engine") }.map(String.init) ?? ""
        XCTAssertTrue(engine.contains("1/2 met"), engine)
        let show = report.split(separator: "\n").first { $0.hasPrefix("show.handler_to_commit") }.map(String.init) ?? ""
        XCTAssertTrue(show.contains("16/33 met") && show.contains("under 200 samples"), show)
        XCTAssertTrue(TimingReport.summarize([], source: "x").contains("No samples yet"))
        XCTAssertEqual(recorder.summary().contains("this run"), true)
    }

    func testLogRotatesInsteadOfGrowingForever() {
        let storage = StorageRoot(url: makeTempDir())
        let log = TimingLog(file: storage.timingLog, maxBytes: 2000)
        for round in 0..<12 {
            for i in 0..<20 { log.append(TimingSample(kind: "key", at: Double(round * 100 + i), ms: ["total": 1.5])) }
            log.flushNow()
        }
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: log.rotatedFile.path))
        XCTAssertEqual(log.rotatedFile.lastPathComponent, "timing.1.jsonl")
        let sizes = [storage.timingLog, log.rotatedFile].map { ((try? fm.attributesOfItem(atPath: $0.path))?[.size] as? Int) ?? 0 }
        XCTAssertLessThan(sizes.reduce(0, +), 2 * 2000 + 2000)
        let loaded = TimingLog.load(file: storage.timingLog)
        XCTAssertEqual(loaded.map(\.at), loaded.map(\.at).sorted(), "oldest first across the rotated file")
        XCTAssertEqual(loaded.last?.at, 1119)
        XCTAssertLessThan(loaded.count, 240, "old samples were dropped")
        XCTAssertGreaterThanOrEqual(loaded.count, 60)
    }

    func testRecorderKeepsABoundedHistory() {
        let recorder = LatencyRecorder()
        for _ in 0..<(LatencyRecorder.capacityPerKind + 50) { recorder.record(kind: "key", ms: ["total": 1]) }
        XCTAssertEqual(recorder.samples["key"]?.count, LatencyRecorder.capacityPerKind)
    }
}
