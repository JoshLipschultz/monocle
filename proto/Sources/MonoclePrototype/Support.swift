import AppKit
import QuartzCore
import os

// MARK: - Options

enum FocusModel: String, CaseIterable, Sendable {
    case nonActivating = "a"
    case activating = "b"
    var title: String {
        switch self {
        case .nonActivating: return "Non-activating panel (a)"
        case .activating: return "Activating panel (b)"
        }
    }
}

enum ListKind: String, CaseIterable, Sendable {
    case table, swiftui, layers
    var title: String {
        switch self {
        case .table: return "NSTableView (table)"
        case .swiftui: return "SwiftUI in NSHostingView (swiftui)"
        case .layers: return "CALayer rows + Core Text (layers)"
        }
    }
}

struct Options: Sendable {
    var focus: FocusModel?
    var list: ListKind?
    var theme: String?
    var selftestOut: String?
    var snapshotDir: String?
    var summarizeDir: String?
    var themesDir: String?
    var metricsOut: String?
    var previousDir: String?

    static let usage = """
    usage: MonoclePrototype [--focus a|b] [--list table|swiftui|layers] [--theme NAME]
                            [--themes-dir DIR] [--metrics-out FILE]
           MonoclePrototype --selftest OUT.json [--focus ..] [--list ..] [--theme ..]
           MonoclePrototype --snapshot DIR [--list ..]
           MonoclePrototype --summarize RESULTS_DIR [--previous EARLIER_RESULTS_DIR]
    """

    static func parse(_ args: [String]) -> Options {
        var o = Options()
        var i = 1
        func fail(_ msg: String) -> Never {
            FileHandle.standardError.write(Data("MonoclePrototype: \(msg)\n\(usage)\n".utf8))
            exit(2)
        }
        func value(_ flag: String) -> String {
            i += 1
            guard i < args.count else { fail("missing value for \(flag)") }
            return args[i]
        }
        while i < args.count {
            let a = args[i]
            switch a {
            case "--focus":
                guard let f = FocusModel(rawValue: value(a)) else { fail("--focus takes a or b") }
                o.focus = f
            case "--list":
                guard let l = ListKind(rawValue: value(a)) else { fail("--list takes table, swiftui or layers") }
                o.list = l
            case "--theme": o.theme = value(a)
            case "--selftest": o.selftestOut = value(a)
            case "--snapshot": o.snapshotDir = value(a)
            case "--summarize": o.summarizeDir = value(a)
            case "--themes-dir": o.themesDir = value(a)
            case "--metrics-out": o.metricsOut = value(a)
            case "--previous": o.previousDir = value(a)
            case "-h", "--help":
                print(usage)
                exit(0)
            default:
                fail("unknown argument \(a)")
            }
            i += 1
        }
        return o
    }

    /// Self-test and snapshot runs never write preferences.
    var isScripted: Bool { selftestOut != nil || snapshotDir != nil }
}

/// The prototype's own preferences domain (not the global domain, not another app's).
@MainActor
struct Settings {
    static let suiteName = "dev.monocle.prototype"
    private let defaults = UserDefaults(suiteName: Settings.suiteName) ?? .standard

    /// The saved chord (Carbon key code and modifier mask), validated. `problem` says
    /// why a saved value was ignored in favour of Option-Space.
    var hotkey: (chord: Hotkey.Chord, problem: String?) {
        Hotkey.Chord.fromStored(keyCode: defaults.object(forKey: "hotkeyKeyCode") as? NSNumber,
                                modifiers: defaults.object(forKey: "hotkeyModifiers") as? NSNumber)
    }
    var theme: String? { defaults.string(forKey: "theme") }
    var focus: FocusModel? { defaults.string(forKey: "focus").flatMap(FocusModel.init(rawValue:)) }
    var list: ListKind? { defaults.string(forKey: "list").flatMap(ListKind.init(rawValue:)) }

    func save(theme: String) { defaults.set(theme, forKey: "theme") }
    func save(focus: FocusModel) { defaults.set(focus.rawValue, forKey: "focus") }
    func save(list: ListKind) { defaults.set(list.rawValue, forKey: "list") }
}

// MARK: - Clock, process facts

/// Seconds on the mach absolute clock; the same timebase CADisplayLink reports.
@inline(__always)
func nowSeconds() -> Double { CACurrentMediaTime() }

enum ProcessFacts {
    private static func rusage() -> rusage_info_v4? {
        var ru = rusage_info_v4()
        let rc = withUnsafeMutablePointer(to: &ru) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return rc == 0 ? ru : nil
    }

    /// Milliseconds since the kernel started this process (includes dyld and runtime start-up).
    static func msSinceProcessStart() -> Double? {
        guard let ru = rusage() else { return nil }
        var tb = mach_timebase_info_data_t()
        mach_timebase_info(&tb)
        let now = mach_absolute_time()
        guard now >= ru.ri_proc_start_abstime else { return nil }
        return Double(now - ru.ri_proc_start_abstime) * Double(tb.numer) / Double(tb.denom) / 1e6
    }

    /// Resident size and physical footprint (what Activity Monitor calls Memory), in MB.
    static func memoryMB() -> (resident: Double, footprint: Double) {
        guard let ru = rusage() else { return (0, 0) }
        return (Double(ru.ri_resident_size) / 1_048_576, Double(ru.ri_phys_footprint) / 1_048_576)
    }
}

/// 1-, 5- and 15-minute load averages, so a report says how busy the machine was.
func loadAverages() -> [Double] {
    var avg = [Double](repeating: 0, count: 3)
    let n = getloadavg(&avg, 3)
    return n > 0 ? avg.prefix(Int(n)).map { ($0 * 100).rounded() / 100 } : []
}

/// SplitMix64 with a fixed seed: every self-test run follows the same jitter schedule.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [lo, hi).
    mutating func uniform(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * Double(next() >> 11) / Double(1 << 53)
    }
}

/// Only one copy may run: two would both register the hotkey (the system accepts
/// that silently) and take key status from each other. A named Mach port is used
/// as the lock, so nothing is written to disk and it vanishes with the process.
@MainActor
enum InstanceGuard {
    private static var port: CFMessagePort?

    static func acquire() -> Bool {
        if port != nil { return true }
        port = CFMessagePortCreateLocal(nil, "dev.monocle.prototype.instance" as CFString, nil, nil, nil)
        return port != nil
    }
}

func logLine(_ s: String) {
    FileHandle.standardError.write(Data("[monocle] \(s)\n".utf8))
}

// MARK: - Metrics

/// Instruments: subsystem dev.monocle.prototype, Points of Interest.
let signposter = OSSignposter(subsystem: "dev.monocle.prototype", category: .pointsOfInterest)

enum Stats {
    /// Nearest-rank percentiles, the same rule the bench uses.
    static func summarize(_ values: [Double]) -> [String: Double] {
        guard !values.isEmpty else { return ["n": 0] }
        let t = values.sorted()
        let n = t.count
        func pct(_ p: Double) -> Double { t[max(0, Int((p * Double(n)).rounded(.up)) - 1)] }
        func r(_ v: Double) -> Double { (v * 10000).rounded() / 10000 }
        return [
            "n": Double(n), "min": r(t[0]), "p50": r(pct(0.50)), "p90": r(pct(0.90)),
            "p99": r(pct(0.99)), "max": r(t[n - 1]), "mean": r(t.reduce(0, +) / Double(n)),
        ]
    }
}

/// In-process recorder: named lists of millisecond samples.
@MainActor
final class Metrics {
    private var samples: [String: [Double]] = [:]
    var enabled = true
    /// Put in front of every name recorded while it is set. The self-test uses
    /// "burst." for its back-to-back phases; live runs and the paced phases use "".
    var prefix = ""

    func record(_ name: String, from t0: Double, to t1: Double) {
        guard enabled else { return }
        samples[prefix + name, default: []].append((t1 - t0) * 1000)
    }
    func record(_ name: String, ms: Double) {
        guard enabled else { return }
        samples[prefix + name, default: []].append(ms)
    }
    /// The name `record` would file a sample under right now, or nil while recording
    /// is off. For a sample whose end point arrives later (a frame callback, a
    /// transaction completion), when the prefix or the switch may have changed.
    func slot(_ name: String) -> String? { enabled ? prefix + name : nil }
    func record(slot: String?, from t0: Double, to t1: Double) {
        guard let slot else { return }
        samples[slot, default: []].append((t1 - t0) * 1000)
    }
    func count(_ name: String) -> Int { samples[name]?.count ?? 0 }
    func values(_ name: String) -> [Double] { samples[name] ?? [] }
    func reset() { samples.removeAll() }
    func summary() -> [String: [String: Double]] {
        samples.mapValues(Stats.summarize)
    }
    func logSummary() {
        for (name, s) in summary().sorted(by: { $0.key < $1.key }) {
            logLine(String(format: "%@  n=%.0f p50=%.3f p90=%.3f p99=%.3f max=%.3f ms", name,
                           s["n"] ?? 0, s["p50"] ?? 0, s["p90"] ?? 0, s["p99"] ?? 0, s["max"] ?? 0))
        }
    }
}

func writeJSON(_ object: Any, to path: String) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    let url = URL(fileURLWithPath: path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}

// MARK: - Frame callbacks

struct FrameInfo: Sendable {
    /// When the callback ran.
    var callback: Double
    /// CADisplayLink.timestamp: the vsync this callback belongs to.
    var timestamp: Double
    /// CADisplayLink.duration.
    var duration: Double
}

/// One-shot "next frame" callbacks from the display link of the panel's view.
/// The link is paused while nothing waits, so an idle app does no per-frame work.
@MainActor
final class FrameWaiter: NSObject {
    private var link: CADisplayLink?
    private var pending: [(id: Int, block: (FrameInfo?) -> Void)] = []
    private var nextID = 0
    private(set) var timeouts = 0

    func attach(to view: NSView) {
        link?.invalidate()
        let l = view.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        l.isPaused = pending.isEmpty  // callbacks already waiting move to the new link
        link = l
    }

    /// Calls `block` at the next display-link callback, or with nil after `timeout`
    /// seconds if the link does not fire (panel hidden, display asleep, screen locked).
    func onNextFrame(timeout: Double = 0.25, _ block: @escaping (FrameInfo?) -> Void) {
        let id = nextID
        nextID += 1
        pending.append((id, block))
        link?.isPaused = false
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self, let i = self.pending.firstIndex(where: { $0.id == id }) else { return }
            let entry = self.pending.remove(at: i)
            self.timeouts += 1
            if self.pending.isEmpty { self.link?.isPaused = true }
            entry.block(nil)
        }
    }

    func nextFrame(timeout: Double = 0.25) async -> FrameInfo? {
        await withCheckedContinuation { c in
            onNextFrame(timeout: timeout) { c.resume(returning: $0) }
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        let info = FrameInfo(callback: nowSeconds(), timestamp: l.timestamp, duration: l.duration)
        let batch = pending
        pending.removeAll()
        l.isPaused = true
        for entry in batch { entry.block(info) }
    }
}
