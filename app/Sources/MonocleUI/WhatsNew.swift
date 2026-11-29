import Foundation
import MonocleCore

/// The top section of app/WHATSNEW.md, which `scripts/make_app.sh` copies into the bundle's
/// Resources (SPEC 24, E). The file is ordinary Markdown: a `## ` heading per release, newest
/// first, with `- ` bullets under it. Only the newest section is read, and at most
/// `maxBullets` of its bullets.
public struct WhatsNew: Equatable, Sendable {
    public static let maxBullets = 6
    /// The bundled file's name in Resources.
    public static let resource = (name: "WHATSNEW", extension: "md")

    /// The newest section's `## ` line, without the hashes ("0.9 · 29 Nov").
    public var heading: String
    /// The newest section's bullets, at most `maxBullets`.
    public var bullets: [String]

    public init(heading: String = "", bullets: [String]) {
        self.heading = heading
        self.bullets = bullets
    }

    /// Identifies the section's content, so the line shows once per edit of WHATSNEW.md and not
    /// once per build: the owner rebuilds many times a day without touching it. FNV-1a over the
    /// heading and the bullets, as 16 hex digits; Swift's `hashValue` changes with every launch.
    public var fingerprint: String {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in ([heading] + bullets).joined(separator: "\n").utf8 {
            h ^= UInt64(byte)
            h = h &* 0x0000_0100_0000_01b3
        }
        let hex = String(h, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }

    /// The newest section, or nil when the text has none. A section without bullets is kept
    /// (the file is there and well formed); it just has no line to show.
    public static func parse(_ markdown: String) -> WhatsNew? {
        var inSection = false
        var heading = ""
        var bullets: [String] = []
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") {
                if inSection { break }
                inSection = true
                heading = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                continue
            }
            guard inSection, bullets.count < maxBullets else { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                let text = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { bullets.append(text) }
            }
        }
        return inSection ? WhatsNew(heading: heading, bullets: bullets) : nil
    }

    /// The file in a bundle's Resources, read and parsed; nil when there is none.
    public static func load(from bundle: Bundle) -> WhatsNew? {
        guard let url = bundle.url(forResource: resource.name, withExtension: resource.extension),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return parse(text)
    }

    /// The header's line under "Monocle": "New: <first bullet>", without its full stop.
    public var headerLine: String? {
        guard var first = bullets.first else { return nil }
        while first.hasSuffix(".") { first.removeLast() }
        return first.isEmpty ? nil : "New: \(first)"
    }
}

/// Shows the What's New line until it has been seen once: on the shows after the bundled
/// section differs from the one last seen (`WhatsNew.fingerprint` against
/// `Settings.lastSeenWhatsNew`). Rebuilds that leave WHATSNEW.md alone, and a downgrade to a build
/// with a section already seen, show nothing. The very first launch (no settings yet) has no
/// earlier Monocle to compare with and only records the section. Settings are reached through a
/// closure so tests pass their own.
///
/// The line counts as seen only once the panel has drawn it in the idle header and then hidden
/// (`LauncherController.onAnnouncementShown`), not when it is handed out: a show that becomes an
/// Instant Send hold, or opens on other text, does not use it up.
@MainActor
public final class WhatsNewAnnouncer {
    private let line: String?
    private let fingerprint: String?
    private let markSeen: @MainActor (String) -> Void
    private var due: Bool

    /// - lastSeen: `Settings.lastSeenWhatsNew`.
    /// - isFirstLaunch: no settings file existed at launch.
    /// - markSeen: stores a fingerprint in `Settings.lastSeenWhatsNew`.
    public init(whatsNew: WhatsNew?, lastSeen: String?, isFirstLaunch: Bool,
                markSeen: @escaping @MainActor (String) -> Void) {
        line = whatsNew?.headerLine
        fingerprint = whatsNew?.fingerprint
        self.markSeen = markSeen
        due = fingerprint != nil && fingerprint != lastSeen
        // Nothing to show for this section (or a first launch): it counts as seen straight away.
        if due, line == nil || isFirstLaunch, let fingerprint {
            due = false
            markSeen(fingerprint)
        }
    }

    /// The line to show under the idle header, until it has been seen.
    public var pendingLine: String? { due ? line : nil }

    /// The pending line was on screen: it is not shown again, now or after a relaunch.
    public func markShown() {
        guard due, let fingerprint else { return }
        due = false
        markSeen(fingerprint)
    }
}
