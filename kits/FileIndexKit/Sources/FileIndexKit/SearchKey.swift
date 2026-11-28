import Foundation

/// Search-key helper: NFC-normalised, case-folded form of a file name.
///
/// File names are stored exactly as the file system returns them (APFS preserves whatever
/// normalisation the creator used, so "é" may be one scalar or two). A search engine should
/// match against `SearchKey.make(name)` and fold the query the same way.
///
/// Cost: ASCII names (99.8% of the measured corpus) take a byte loop with no Foundation call;
/// other names go through Foundation's canonical composition and case folding (allocates).
public enum SearchKey {
    /// NFC + case-folded key for `name`.
    public static func make(_ name: String) -> String {
        var copy = name
        let ascii: String? = copy.withUTF8 { bytes -> String? in
            for b in bytes where b >= 0x80 { return nil }
            return String(unsafeUninitializedCapacity: bytes.count) { out in
                for i in 0..<bytes.count { out[i] = asciiLower(bytes[i]) }
                return bytes.count
            }
        }
        if let ascii { return ascii }
        // Fold case on the composed form, then compose again: folding can produce
        // sequences that are no longer in NFC.
        let composed = name.precomposedStringWithCanonicalMapping
        let folded = composed.folding(options: .caseInsensitive, locale: nil)
        return folded.precomposedStringWithCanonicalMapping
    }

    /// Appends the search key of a UTF-8 name to `output` and returns the number of bytes
    /// appended. Allocation-free for ASCII names once `output` has capacity; this is the form
    /// to use when building an engine's name arena.
    @discardableResult
    public static func append(nameBytes: UnsafeBufferPointer<UInt8>, to output: inout [UInt8]) -> Int {
        var isASCII = true
        for b in nameBytes where b >= 0x80 { isASCII = false; break }
        if isASCII {
            for b in nameBytes { output.append(asciiLower(b)) }
            return nameBytes.count
        }
        let key = make(String(decoding: nameBytes, as: UTF8.self))
        let before = output.count
        output.append(contentsOf: key.utf8)
        return output.count - before
    }
}
