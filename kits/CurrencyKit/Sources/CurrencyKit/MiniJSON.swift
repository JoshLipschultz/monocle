import Foundation

/// A small strict JSON reader used for the rates response and the cache file.
///
/// Why not `JSONSerialization` / `JSONDecoder`: numbers must reach
/// `StrictDecimal` as their original text (never through `Double`), duplicate
/// keys must be visible rather than silently merged, and input size and
/// nesting must be bounded. Not on the keystroke path.
enum MiniJSON {
    struct Member {
        let key: String
        let value: Value
    }

    indirect enum Value {
        /// Members in document order, duplicates included.
        case object([Member])
        case array([Value])
        case string(String)
        /// The number literal exactly as written.
        case number(String)
        case bool(Bool)
        case null

        /// The members of an object, nil for any other value.
        var members: [Member]? {
            if case let .object(members) = self { return members }
            return nil
        }
    }

    static let maxBytes = 1 << 20
    static let maxDepth = 8

    /// Nil for anything that is not one complete JSON document within the
    /// size and depth bounds.
    static func parse(_ data: Data) -> Value? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        var reader = Reader(bytes: [UInt8](data))
        reader.skipBOM()
        reader.skipWhitespace()
        guard let value = reader.value(depth: 0) else { return nil }
        reader.skipWhitespace()
        return reader.atEnd ? value : nil
    }

    private struct Reader {
        let bytes: [UInt8]
        var i = 0

        var atEnd: Bool { i == bytes.count }

        mutating func skipBOM() {
            if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { i = 3 }
        }

        mutating func skipWhitespace() {
            while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x0A || bytes[i] == 0x0D || bytes[i] == 0x09 { i += 1 }
        }

        mutating func consume(_ byte: UInt8) -> Bool {
            guard i < bytes.count, bytes[i] == byte else { return false }
            i += 1
            return true
        }

        mutating func literal(_ text: StaticString) -> Bool {
            let count = text.utf8CodeUnitCount
            guard i + count <= bytes.count else { return false }
            let matches = text.withUTF8Buffer { buffer in
                (0..<count).allSatisfy { bytes[i + $0] == buffer[$0] }
            }
            if matches { i += count }
            return matches
        }

        mutating func value(depth: Int) -> Value? {
            guard i < bytes.count else { return nil }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                guard depth < MiniJSON.maxDepth else { return nil }
                i += 1
                var members: [Member] = []
                skipWhitespace()
                if consume(UInt8(ascii: "}")) { return .object(members) }
                while true {
                    skipWhitespace()
                    guard let key = string() else { return nil }
                    skipWhitespace()
                    guard consume(UInt8(ascii: ":")) else { return nil }
                    skipWhitespace()
                    guard let member = value(depth: depth + 1) else { return nil }
                    members.append(Member(key: key, value: member))
                    skipWhitespace()
                    if consume(UInt8(ascii: ",")) { continue }
                    return consume(UInt8(ascii: "}")) ? .object(members) : nil
                }
            case UInt8(ascii: "["):
                guard depth < MiniJSON.maxDepth else { return nil }
                i += 1
                var items: [Value] = []
                skipWhitespace()
                if consume(UInt8(ascii: "]")) { return .array(items) }
                while true {
                    skipWhitespace()
                    guard let item = value(depth: depth + 1) else { return nil }
                    items.append(item)
                    skipWhitespace()
                    if consume(UInt8(ascii: ",")) { continue }
                    return consume(UInt8(ascii: "]")) ? .array(items) : nil
                }
            case UInt8(ascii: "\""):
                return string().map(Value.string)
            case UInt8(ascii: "t"):
                return literal("true") ? .bool(true) : nil
            case UInt8(ascii: "f"):
                return literal("false") ? .bool(false) : nil
            case UInt8(ascii: "n"):
                return literal("null") ? .null : nil
            case UInt8(ascii: "-"), UInt8(ascii: "0")...UInt8(ascii: "9"):
                return number()
            default:
                return nil
            }
        }

        /// Captures the literal's text; the grammar is checked here so that
        /// "01", "1." or "-" fail the whole document.
        mutating func number() -> Value? {
            let start = i
            func digit(_ at: Int) -> Bool { at < bytes.count && bytes[at] >= 48 && bytes[at] <= 57 }
            if bytes[i] == UInt8(ascii: "-") { i += 1 }
            guard digit(i) else { return nil }
            if bytes[i] == UInt8(ascii: "0") { i += 1 } else { while digit(i) { i += 1 } }
            if i < bytes.count, bytes[i] == UInt8(ascii: ".") {
                i += 1
                guard digit(i) else { return nil }
                while digit(i) { i += 1 }
            }
            if i < bytes.count, bytes[i] == UInt8(ascii: "e") || bytes[i] == UInt8(ascii: "E") {
                i += 1
                if i < bytes.count, bytes[i] == UInt8(ascii: "+") || bytes[i] == UInt8(ascii: "-") { i += 1 }
                guard digit(i) else { return nil }
                while digit(i) { i += 1 }
            }
            return .number(String(decoding: bytes[start..<i], as: UTF8.self))
        }

        mutating func string() -> String? {
            guard consume(UInt8(ascii: "\"")) else { return nil }
            var out: [UInt8] = []
            while i < bytes.count {
                let byte = bytes[i]
                i += 1
                switch byte {
                case UInt8(ascii: "\""):
                    // Reject invalid UTF-8 rather than repairing it.
                    return String(validating: out, as: UTF8.self)
                case UInt8(ascii: "\\"):
                    guard i < bytes.count else { return nil }
                    let escape = bytes[i]
                    i += 1
                    switch escape {
                    case UInt8(ascii: "\""): out.append(0x22)
                    case UInt8(ascii: "\\"): out.append(0x5C)
                    case UInt8(ascii: "/"): out.append(0x2F)
                    case UInt8(ascii: "b"): out.append(0x08)
                    case UInt8(ascii: "f"): out.append(0x0C)
                    case UInt8(ascii: "n"): out.append(0x0A)
                    case UInt8(ascii: "r"): out.append(0x0D)
                    case UInt8(ascii: "t"): out.append(0x09)
                    case UInt8(ascii: "u"):
                        guard let first = hex4() else { return nil }
                        var scalarValue = first
                        if (0xD800...0xDBFF).contains(first) {
                            guard consume(UInt8(ascii: "\\")), consume(UInt8(ascii: "u")),
                                  let second = hex4(), (0xDC00...0xDFFF).contains(second) else { return nil }
                            scalarValue = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
                        }
                        guard let scalar = Unicode.Scalar(scalarValue) else { return nil }
                        out.append(contentsOf: Array(String(Character(scalar)).utf8))
                    default:
                        return nil
                    }
                case 0x00...0x1F:
                    return nil
                default:
                    out.append(byte)
                }
            }
            return nil
        }

        mutating func hex4() -> UInt32? {
            guard i + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for _ in 0..<4 {
                let b = bytes[i]
                i += 1
                switch b {
                case 48...57: value = value << 4 | UInt32(b - 48)
                case 65...70: value = value << 4 | UInt32(b - 55)
                case 97...102: value = value << 4 | UInt32(b - 87)
                default: return nil
                }
            }
            return value
        }
    }
}
