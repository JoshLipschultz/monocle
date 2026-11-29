import Foundation
import os

/// Instruments: subsystem app.monocle.personal, Points of Interest.
public enum Signposts {
    public static let signposter = OSSignposter(subsystem: "app.monocle.personal", category: .pointsOfInterest)
}

/// One measured event from a REAL key press or hotkey press, with its sub-intervals in milliseconds.
public struct TimingSample: Codable, Sendable, Equatable {
    /// "show" (hotkey to panel shown), "key" (keystroke to results committed) or "select" (arrow key).
    public var kind: String
    /// Seconds since 1970.
    public var at: Double
    /// Interval name to milliseconds. See `TimingReport.intervals` for the names.
    public var ms: [String: Double]
    /// Query length in characters ("key" only).
    public var queryLength: Int?
    public var resultCount: Int?

    public init(kind: String, at: Double, ms: [String: Double], queryLength: Int? = nil, resultCount: Int? = nil) {
        self.kind = kind
        self.at = at
        self.ms = ms
        self.queryLength = queryLength
        self.resultCount = resultCount
    }
}

public struct IntervalStats: Sendable, Equatable {
    public var n: Int
    public var min, p50, p90, p99, max: Double

    /// Nearest-rank percentiles, the rule the benchmark uses.
    public init?(_ values: [Double]) {
        guard !values.isEmpty else { return nil }
        let t = values.sorted()
        func pct(_ p: Double) -> Double { t[Swift.max(0, Int((p * Double(t.count)).rounded(.up)) - 1)] }
        n = t.count
        min = t[0]; p50 = pct(0.50); p90 = pct(0.90); p99 = pct(0.99); max = t[t.count - 1]
    }
}

/// Appends timing samples to `<storage>/Logs/timing.jsonl`, one JSON object per
/// line. Lines are buffered and written on a utility queue, never on the
/// keystroke path. When the file passes `maxBytes` it becomes `timing.1.jsonl`
/// (replacing the previous one), so the log holds at most about twice that.
public final class TimingLog: @unchecked Sendable {
    public let file: URL
    public let maxBytes: Int
    private let queue = DispatchQueue(label: "app.monocle.personal.timing-log", qos: .utility)
    private let lock = NSLock()
    private var pending: [TimingSample] = []
    private var flushScheduled = false

    public init(file: URL, maxBytes: Int = 1_000_000) {
        self.file = file
        self.maxBytes = maxBytes
    }

    public var rotatedFile: URL {
        file.deletingPathExtension().appendingPathExtension("1").appendingPathExtension(file.pathExtension)
    }

    /// Cheap on the calling thread: the sample is only queued. Encoding and writing happen on the utility queue.
    public func append(_ sample: TimingSample) {
        lock.lock()
        pending.append(sample)
        let schedule = !flushScheduled
        flushScheduled = true
        lock.unlock()
        if schedule { queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.writePending() } }
    }

    /// Writes what is buffered and waits for it. For tests and for quitting.
    public func flushNow() { queue.sync { writePending() } }

    private func writePending() {
        lock.lock()
        let samples = pending
        pending.removeAll()
        flushScheduled = false
        lock.unlock()
        let encoder = JSONEncoder()
        let lines = samples.compactMap { try? encoder.encode($0) }
        guard !lines.isEmpty else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: file.path))?[.size] as? Int, size >= maxBytes {
            try? fm.removeItem(at: rotatedFile)
            try? fm.moveItem(at: file, to: rotatedFile)
        }
        var blob = Data()
        for l in lines { blob.append(l); blob.append(0x0A) }
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: blob)
        } else {
            try? blob.write(to: file)
        }
    }

    /// Every sample on disk, oldest first (rotated file, then the current one). Bad lines are skipped.
    public static func load(file: URL) -> [TimingSample] {
        let log = TimingLog(file: file)
        var out: [TimingSample] = []
        let decoder = JSONDecoder()
        for f in [log.rotatedFile, file] {
            guard let data = try? Data(contentsOf: f) else { continue }
            for line in data.split(separator: 0x0A) {
                if let s = try? decoder.decode(TimingSample.self, from: Data(line)) { out.append(s) }
            }
        }
        return out
    }
}

/// In-memory recorder for the running app, with an optional on-disk log.
/// Signposts are emitted by the caller around the same intervals.
@MainActor
public final class LatencyRecorder {
    public static let capacityPerKind = 2000
    /// The oldest samples are dropped this many at a time, so a full history costs nothing per record.
    static let dropBlock = 250
    /// Per kind, oldest first: the last `capacityPerKind` samples.
    public var samples: [String: [TimingSample]] { store.mapValues { Array($0.suffix(LatencyRecorder.capacityPerKind)) } }
    private var store: [String: [TimingSample]] = [:]
    public var log: TimingLog?
    public var clock: any MonocleClock

    public init(log: TimingLog? = nil, clock: any MonocleClock = SystemClock()) {
        self.log = log
        self.clock = clock
    }

    public func record(kind: String, ms: [String: Double], queryLength: Int? = nil, resultCount: Int? = nil) {
        let sample = TimingSample(kind: kind, at: clock.now().timeIntervalSince1970, ms: ms,
                                  queryLength: queryLength, resultCount: resultCount)
        // In place: no copy of the history. The array may run `dropBlock` over capacity before it is trimmed.
        store[kind, default: []].append(sample)
        if store[kind]!.count >= LatencyRecorder.capacityPerKind + LatencyRecorder.dropBlock {
            store[kind]!.removeFirst(LatencyRecorder.dropBlock)
        }
        log?.append(sample)
    }

    /// How often something rare happened this run, by name (`TimingReport.counterNames`): not a
    /// duration, so it is kept apart from the samples and their percentiles. Each one is also
    /// written to the log as a `TimingReport.countKind` line, so the report on disk can add them up.
    public private(set) var counts: [String: Int] = [:]

    public func count(_ name: String, by n: Int = 1) {
        counts[name, default: 0] += n
        log?.append(TimingSample(kind: TimingReport.countKind, at: clock.now().timeIntervalSince1970, ms: [name: Double(n)]))
    }

    public var allSamples: [TimingSample] { samples.values.flatMap { $0 }.sorted { $0.at < $1.at } }

    /// The report for this run's samples.
    public func summary() -> String {
        let tally = counts.map { TimingSample(kind: TimingReport.countKind, at: 0, ms: [$0.key: Double($0.value)]) }
        return TimingReport.summarize(allSamples + tally, source: "this run")
    }
}

/// Turns samples into the text shown by "Show timing summary" and printed by `Monocle --timing-report`.
public enum TimingReport {
    /// Intervals in report order: (kind, name, what it measures, target p50, target p99) with targets from SPEC 3.
    public static let intervals: [(kind: String, name: String, meaning: String, p50: Double?, p99: Double?)] = [
        ("show", "event_to_handler", "hotkey event stamped by the system -> handler entered", nil, nil),
        ("show", "handler_to_ordered_front", "handler -> panel ordered front and key", nil, nil),
        ("show", "handler_to_commit", "handler -> layer tree handed to the render server (SPEC 3 row 1, in-process end)", 16, 33),
        ("key", "event_to_dispatch", "key-down stamped by the system -> reaches the panel", nil, nil),
        ("key", "dispatch_to_text_change", "AppKit key handling and the text system", nil, nil),
        ("key", "engine", "providers + ranker + sort (SPEC 3 row 2a)", 1, 2),
        ("key", "rows", "row models and list update", nil, nil),
        ("key", "display", "layout and drawing of the visible rows", nil, nil),
        ("key", "commit", "transaction commit and flush", nil, nil),
        ("key", "total", "key-down event -> results committed (SPEC 3 row 2)", 4, 8),
        ("select", "total", "arrow key -> selection committed", nil, nil),
    ]

    /// The kind of a log line that counts an occurrence instead of timing one (`LatencyRecorder.count`).
    public static let countKind = "count"
    /// First-keystroke safety (SPEC 24, E): a letter typed with the hotkey's Option still held
    /// was typed as the plain letter; keys typed before the field was ready were replayed.
    public static let counterNames: [(name: String, meaning: String)] = [
        ("firstKeyRewritten", "keys typed with the hotkey's Option still held, typed without it"),
        ("typeAheadReplayed", "keys that arrived before the field was ready, replayed into it"),
    ]

    /// Occurrences by name, summed over the count lines.
    public static func counts(_ samples: [TimingSample]) -> [String: Int] {
        var out: [String: Int] = [:]
        for s in samples where s.kind == countKind { for (k, v) in s.ms { out[k, default: 0] += Int(v) } }
        return out
    }

    public static func stats(_ samples: [TimingSample]) -> [String: IntervalStats] {
        var values: [String: [Double]] = [:]
        for s in samples where s.kind != countKind { for (k, v) in s.ms { values["\(s.kind).\(k)", default: []].append(v) } }
        return values.compactMapValues { IntervalStats($0) }
    }

    public static func summarize(_ all: [TimingSample], source: String) -> String {
        let tally = counts(all)
        let samples = all.filter { $0.kind != countKind }
        let st = stats(samples)
        var lines = ["Monocle timing summary (\(source)): \(samples.count) samples from real key presses, milliseconds"]
        if samples.isEmpty {
            lines.append("No samples yet. Press the hotkey and type; every real press is recorded.")
            return lines.joined(separator: "\n") + "\n"
        }
        func f(_ v: Double) -> String { String(format: "%7.2f", v) }
        lines.append("interval                          n     min     p50     p90     p99     max  target p50/p99")
        var known = Set<String>()
        for i in intervals {
            let key = "\(i.kind).\(i.name)"
            known.insert(key)
            guard let s = st[key] else { continue }
            var line = key.padding(toLength: 30, withPad: " ", startingAt: 0)
                + String(format: "%5d", s.n) + " " + f(s.min) + " " + f(s.p50) + " " + f(s.p90) + " " + f(s.p99) + " " + f(s.max)
            if let t50 = i.p50, let t99 = i.p99 {
                let ok = s.p50 <= t50 && s.p99 <= t99
                line += String(format: "  %g/%g %@", t50, t99, ok ? "met" : "MISSED")
                if s.n < 200 { line += " (under 200 samples)" }
            }
            lines.append(line)
        }
        for key in st.keys.sorted() where !known.contains(key) {
            guard let s = st[key] else { continue }
            lines.append(key.padding(toLength: 30, withPad: " ", startingAt: 0)
                + String(format: "%5d", s.n) + " " + f(s.min) + " " + f(s.p50) + " " + f(s.p90) + " " + f(s.p99) + " " + f(s.max))
        }
        lines.append("")
        for i in intervals where st["\(i.kind).\(i.name)"] != nil {
            lines.append("  \(i.kind).\(i.name): \(i.meaning)")
        }
        if !tally.isEmpty {
            lines.append("")
            let known = counterNames.map(\.name)
            for name in known + tally.keys.filter({ !known.contains($0) }).sorted() {
                guard let n = tally[name] else { continue }
                let meaning = counterNames.first { $0.name == name }?.meaning
                lines.append("count.\(name): \(n)" + (meaning.map { "  (\($0))" } ?? ""))
            }
        }
        lines.append("")
        lines.append("Timings end when the process hands its layer tree to the render server. Compositing and")
        lines.append("scan-out (at least one 8.3 ms frame) are not visible from inside the process.")
        return lines.joined(separator: "\n") + "\n"
    }

    /// The report for everything logged under a storage root.
    public static func report(storage: StorageRoot) -> String {
        summarize(TimingLog.load(file: storage.timingLog), source: "timing log on disk")
    }
}
