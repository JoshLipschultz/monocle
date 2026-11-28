import Foundation

/// One-line titles for launcher rows.
public enum ClipboardTitle {
    /// Collapses every run of whitespace, newlines and control characters into
    /// a single space, trims both ends, and truncates to `limit` characters
    /// (grapheme clusters), the last of which is "…" when text was cut.
    ///
    /// The result is also bounded in bytes: a single cluster longer than
    /// `maxClusterBytes` UTF-8 bytes (stacked combining marks, "zalgo" text)
    /// is cut to its leading scalars, so a title never exceeds
    /// `limit * maxClusterBytes` bytes. Any `limit` is safe, including
    /// `Int.max` (values below 1 are treated as 1).
    ///
    /// Cost: O(limit), not O(text length): scanning stops as soon as the limit
    /// is exceeded, so a megabyte of text costs the same as a sentence.
    /// One String allocation for ordinary titles.
    public static func make(from text: String, limit: Int) -> String {
        let limit = max(1, limit)
        var out = String()
        // No arithmetic on `limit`: it may be Int.max.
        out.reserveCapacity(min(text.utf8.count, limit, 256))
        var count = 0
        var pendingSpace = false
        var truncated = false
        for ch in text {
            if isSeparator(ch) {
                pendingSpace = count > 0
                continue
            }
            // Adding this character (plus a pending space) must still fit.
            let needed = pendingSpace ? 2 : 1
            if count + needed > limit {
                truncated = true
                break
            }
            if pendingSpace {
                out.append(" ")
                count += 1
                pendingSpace = false
            }
            if ch.utf8.count > maxClusterBytes {
                // An oversized cluster: keep only its leading scalars.
                var bytes = 0
                for scalar in ch.unicodeScalars {
                    let size = UTF8.width(scalar)
                    if bytes + size > maxClusterBytes { break }
                    out.unicodeScalars.append(scalar)
                    bytes += size
                }
            } else {
                out.append(ch)
            }
            count += 1
        }
        if truncated {
            // Make room for the ellipsis inside the limit.
            while count > limit - 1, !out.isEmpty {
                out.removeLast()
                count -= 1
            }
            while out.last == " " { out.removeLast() }
            out.append("…")
        }
        return out
    }

    /// Largest grapheme cluster, in UTF-8 bytes, copied whole into a title.
    /// Ordinary clusters (emoji families, flags) are under 40 bytes.
    public static let maxClusterBytes = 64

    /// True when `text` has nothing a title could show: it is empty or made
    /// only of whitespace, control and invisible format characters. Stops at
    /// the first visible character.
    public static func isBlank(_ text: String) -> Bool {
        !text.contains { !isSeparator($0) }
    }

    @inline(__always)
    static func isSeparator(_ ch: Character) -> Bool {
        if ch.isWhitespace || ch.isNewline { return true }
        // Control and format-only characters (NUL, escape, zero-width space, BOM).
        for scalar in ch.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .spaceSeparator:
                continue
            default:
                return false
            }
        }
        return true
    }
}
