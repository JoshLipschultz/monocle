import Foundation
@testable import MonocleCore

/// SplitMix64 with a fixed seed: the synthetic names are the same on every run
/// and on every machine. No test reads real file or app names.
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
    mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}

enum Synthetic {
    static let words = ["safari", "slack", "notes", "report", "final", "draft", "photo", "shop", "chrome", "google",
                        "chess", "code", "visual", "studio", "terminal", "calendar", "mail", "music", "preview",
                        "system", "settings", "what", "app", "store", "invoice", "tax", "budget", "plan", "readme",
                        "index", "main", "test", "data", "img", "screen", "shot", "x", "pro", "max", "é", "naïve"]
    static let separators = [" ", "-", "_", ".", "", "", " "]

    /// Names shaped like app and file names: mixed case, separators, digits, some non-ASCII.
    static func names(_ n: Int, seed: UInt64) -> [String] {
        var rng = SeededRandom(seed: seed)
        var out: [String] = []
        out.reserveCapacity(n)
        for _ in 0..<n {
            var s = ""
            let parts = 1 + rng.below(4)
            for p in 0..<parts {
                var w = words[rng.below(words.count)]
                switch rng.below(4) {
                case 0: w = w.prefix(1).uppercased() + w.dropFirst()
                case 1: w = w.uppercased()
                default: break
                }
                s += w
                if rng.below(5) == 0 { s += String(rng.below(2030)) }
                if p < parts - 1 { s += separators[rng.below(separators.count)] }
            }
            if rng.below(3) == 0 { s += [".txt", ".pdf", ".swift", ".mp3", ".app"][rng.below(5)] }
            out.append(s)
        }
        return out
    }

    static let queries = ["s", "e", "a", "x", "2", ".", "sa", "re", "ps", "ch", "gc", "20", "saf", "rep", "cod", "vsc",
                          "term", "photo", "notes", "what", "s s", "p.s", "t_d", "x-", "readme", "report final",
                          "é", "zzzz", "SA", "Ps", "calendarmail", "a1", "1a"]
}

/// The folders `makeTempDir` made, deleted when the test process ends: the tests that use them
/// do not clean up one by one, and nothing may be left behind in the temporary directory.
private final class TemporaryFolders: @unchecked Sendable {
    static let shared = TemporaryFolders()
    private let lock = NSLock()
    private var urls: [URL] = []
    private init() { atexit { TemporaryFolders.shared.removeAll() } }
    func add(_ url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    func removeAll() {
        lock.lock(); let all = urls; urls = []; lock.unlock()
        for url in all { try? FileManager.default.removeItem(at: url) }
    }
}

func makeTempDir(_ label: String = "monocle-tests") -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(label)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    TemporaryFolders.shared.add(url)
    return url
}
