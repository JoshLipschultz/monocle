import Foundation

/// One-line titles for launcher rows.
public enum ClipboardTitle {
    /// Collapses every run of whitespace, newlines and control characters into
    /// a single space, trims both ends, and truncates to `limit` characters
    /// (grapheme clusters), the last of which is "…" when text was cut.
    ///
    /// Cost: O(limit), not O(text length): scanning stops as soon as the limit
    /// is exceeded, so a megabyte of text costs the same as a sentence.
    /// One String allocation.
    public static func make(from text: String, limit: Int) -> String {
        let limit = max(1, limit)
        var out = String()
        out.reserveCapacity(min(text.utf8.count, limit * 2))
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
            out.append(ch)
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

    @inline(__always)
    private static func isSeparator(_ ch: Character) -> Bool {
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
