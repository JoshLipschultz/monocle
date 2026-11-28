/// Strict percent-encoding for URL query values.
///
/// Only the RFC 3986 "unreserved" set (`A-Z a-z 0-9 - . _ ~`) is left literal.
/// Everything else, including space, `+`, `&`, `#`, `%`, `=`, `/` and every
/// non-ASCII byte, becomes `%XX` (upper-case hex) over the UTF-8 bytes.
/// The input is never Unicode-normalised.
///
/// Cost: two linear passes over the UTF-8 bytes and exactly one allocation
/// (the result string). About 3 bytes out per non-unreserved byte in.
public enum PercentEncoding {
    /// Returns `text` percent-encoded for use as a query value.
    public static func encode(_ text: some StringProtocol) -> String {
        let length = encodedLength(text)
        if length == 0 { return "" }
        return String(unsafeUninitializedCapacity: length) { buffer in
            var i = 0
            for byte in text.utf8 {
                if isUnreserved(byte) {
                    buffer[i] = byte
                    i &+= 1
                } else {
                    buffer[i] = 0x25 // %
                    buffer[i &+ 1] = hexDigit(byte >> 4)
                    buffer[i &+ 2] = hexDigit(byte & 0x0F)
                    i &+= 3
                }
            }
            return i
        }
    }

    /// Number of bytes (= characters, the output is ASCII) `encode` would produce.
    /// One linear pass, no allocation.
    public static func encodedLength(_ text: some StringProtocol) -> Int {
        var total = 0
        for byte in text.utf8 {
            total &+= isUnreserved(byte) ? 1 : 3
        }
        return total
    }

    @inline(__always)
    static func isUnreserved(_ b: UInt8) -> Bool {
        switch b {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39, 0x2D, 0x2E, 0x5F, 0x7E: return true
        default: return false
        }
    }

    @inline(__always)
    private static func hexDigit(_ nibble: UInt8) -> UInt8 {
        nibble < 10 ? 0x30 &+ nibble : 0x41 &+ (nibble &- 10)
    }
}
