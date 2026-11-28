import Foundation

/// Turns typed text into the key that picks are stored under.
///
/// Rule (identical on the record path and the hot path, because both call
/// ``withNormalized(_:_:)``): lower-case, Unicode NFC, every run of whitespace
/// becomes one space, leading and trailing whitespace removed. Diacritics and
/// punctuation are kept ("café" and "cafe" are different queries).
public enum QueryNormalizer {

    /// Raw input longer than this (UTF-8 bytes) is not learned; it normalises
    /// to the empty key. Bounds the stack buffer used by the fast path.
    static let maxRawBytes = 1_024

    /// The normalised key for `query`, as a String (allocates; not for the hot path).
    public static func normalize(_ query: String) -> String {
        withNormalized(query) { String(decoding: $0, as: UTF8.self) }
    }

    /// Calls `body` with the normalised UTF-8 bytes of `query`.
    ///
    /// Cost: for ASCII input (the common case) one pass over the bytes into a
    /// stack buffer, no heap allocation. Non-ASCII input goes through
    /// Foundation's lower-casing and NFC, which allocates a few small strings.
    static func withNormalized<R>(_ query: String, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
        let raw = query.utf8
        let count = raw.count
        if count == 0 || count > maxRawBytes {
            return body(UnsafeBufferPointer(start: nil, count: 0))
        }
        var ascii = true
        for b in raw where b >= 0x80 { ascii = false; break }
        if !ascii {
            var general = generalNormalize(query)
            return general.withUTF8 { body($0) }
        }
        return withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { buf in
            var n = 0
            var pendingSpace = false
            for var b in raw {
                if b == 0x20 || (b >= 0x09 && b <= 0x0D) {
                    pendingSpace = n > 0
                    continue
                }
                if pendingSpace { buf[n] = 0x20; n += 1; pendingSpace = false }
                if b >= 0x41 && b <= 0x5A { b += 0x20 }
                buf[n] = b
                n += 1
            }
            return body(UnsafeBufferPointer(rebasing: buf[0..<n]))
        }
    }

    /// The general (allocating) implementation; for ASCII it must agree with
    /// the fast path byte for byte (tested).
    static func generalNormalize(_ query: String) -> String {
        if query.utf8.count > maxRawBytes { return "" }
        let folded = query.lowercased().precomposedStringWithCanonicalMapping
        var out = ""
        out.reserveCapacity(folded.utf8.count)
        var pendingSpace = false
        for ch in folded {
            if ch.isWhitespace {
                pendingSpace = !out.isEmpty
                continue
            }
            if pendingSpace { out.append(" "); pendingSpace = false }
            out.append(ch)
        }
        return out
    }
}
