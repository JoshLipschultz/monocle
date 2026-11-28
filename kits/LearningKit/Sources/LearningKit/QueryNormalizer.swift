import Foundation

/// Turns what the user typed into the key learned picks are stored under.
///
/// Rules: surrounding whitespace is trimmed, the text is lower-cased, and the
/// result is in Unicode NFC. Inner whitespace is kept as typed. Idempotent.
///
/// Cost: pure-ASCII input (99.8% of the corpus in the spec) is handled in
/// place in a caller-owned byte buffer with no allocation. Non-ASCII input
/// goes through Foundation and allocates a few short strings.
public enum QueryNormalizer {
    /// Inputs longer than this many UTF-8 bytes are not normalised (they are
    /// far beyond any learnable query); `normalize` returns nil for them.
    static let maxInputBytes = 4_096

    /// The normalised form of `raw`, or nil when `raw` is absurdly long.
    public static func normalize(_ raw: String) -> String? {
        var buffer: [UInt8] = []
        guard normalize(raw, into: &buffer) else { return nil }
        return String(decoding: buffer, as: UTF8.self)
    }

    /// Writes the normalised UTF-8 bytes of `raw` into `buffer` (replacing
    /// its contents, keeping its capacity). Returns false, leaving `buffer`
    /// empty, when `raw` is longer than `maxInputBytes`.
    static func normalize(_ raw: String, into buffer: inout [UInt8]) -> Bool {
        buffer.removeAll(keepingCapacity: true)
        var ascii = true
        for byte in raw.utf8 {
            if buffer.count >= maxInputBytes { buffer.removeAll(keepingCapacity: true); return false }
            if byte >= 0x80 { ascii = false; break }
            buffer.append(byte)
        }
        if ascii {
            var lower = 0
            var upper = buffer.count
            while lower < upper, isASCIIWhitespace(buffer[lower]) { lower += 1 }
            while upper > lower, isASCIIWhitespace(buffer[upper - 1]) { upper -= 1 }
            var out = 0
            for index in lower..<upper {
                let byte = buffer[index]
                buffer[out] = (byte >= 0x41 && byte <= 0x5A) ? byte | 0x20 : byte
                out += 1
            }
            buffer.removeLast(buffer.count - out)
            return true
        }
        buffer.removeAll(keepingCapacity: true)
        if raw.utf8.count > maxInputBytes { return false }
        let slow = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .precomposedStringWithCanonicalMapping
        buffer.append(contentsOf: slow.utf8)
        return true
    }

    @inline(__always)
    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || (byte >= 0x09 && byte <= 0x0D)
    }
}

/// Byte-level helpers over normalised query keys. Normalised keys are NFC,
/// so byte equality is the right equality for them (not for item ids).
enum KeyBytes {
    /// FNV-1a, 64-bit, over `bytes[0..<count]`. Deterministic across launches,
    /// which the persisted data does not depend on but tests may.
    @inline(__always)
    static func hash(_ bytes: UnsafeBufferPointer<UInt8>, _ count: Int) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        var i = 0
        while i < count {
            h ^= UInt64(bytes[i])
            h = h &* 0x0000_0100_0000_01B3
            i += 1
        }
        return h
    }

    @inline(__always)
    static func isScalarStart(_ byte: UInt8) -> Bool { byte & 0xC0 != 0x80 }

    /// Whether `key`'s UTF-8 starts with `bytes[0..<count]`; if `exact`, also
    /// requires equal length.
    @inline(__always)
    static func matches(_ key: String, _ bytes: UnsafeBufferPointer<UInt8>, _ count: Int, exact: Bool) -> Bool {
        let result = key.utf8.withContiguousStorageIfAvailable { k -> Bool in
            if exact ? k.count != count : k.count < count { return false }
            if count == 0 { return true }
            return memcmp(k.baseAddress!, bytes.baseAddress!, count) == 0
        }
        if let result { return result }
        let k = Array(key.utf8)
        if exact ? k.count != count : k.count < count { return false }
        for i in 0..<count where k[i] != bytes[i] { return false }
        return true
    }

    /// Unicode scalars in `key`'s UTF-8 after the first `from` bytes.
    @inline(__always)
    static func scalarCount(_ key: String, from: Int) -> Int {
        let result = key.utf8.withContiguousStorageIfAvailable { k -> Int in
            var n = 0
            var i = from
            while i < k.count { if isScalarStart(k[i]) { n += 1 }; i += 1 }
            return n
        }
        if let result { return result }
        return key.utf8.dropFirst(from).reduce(0) { $0 + (isScalarStart($1) ? 1 : 0) }
    }

    /// Byte lengths of the prefixes of `key` that are 1...`maxDistance`
    /// scalars shorter, nearest first, excluding the empty prefix.
    static func shorterPrefixLengths(_ key: String, maxDistance: Int) -> [Int] {
        let bytes = Array(key.utf8)
        var result: [Int] = []
        var j = bytes.count - 1
        while j > 0, result.count < maxDistance {
            if isScalarStart(bytes[j]) { result.append(j) }
            j -= 1
        }
        return result
    }

    static func hash(of key: String) -> UInt64 {
        let bytes = Array(key.utf8)
        return bytes.withUnsafeBufferPointer { hash($0, $0.count) }
    }

    static func hash(of key: String, prefixLength: Int) -> UInt64 {
        let bytes = Array(key.utf8)
        return bytes.withUnsafeBufferPointer { hash($0, prefixLength) }
    }
}
