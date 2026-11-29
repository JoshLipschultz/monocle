import Foundation

/// JSON re-spaced character by character, so keys keep their order and numbers their spelling
/// (`JSONSerialization` would reorder an object's keys and rewrite 1.0 as 1). Validity is
/// JSONSerialization's: only text it parses as an object or an array is ever re-spaced.
enum JSONText {
    static func isJSON(_ text: String) -> Bool {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else { return false }
        return object is [Any] || object is [String: Any]
    }

    /// Every character outside strings that is whitespace dropped.
    static func minified(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        var inString = false
        var escaped = false
        for ch in text {
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
                out.append(ch)
            } else if !ch.isWhitespace {
                out.append(ch)
            }
        }
        return out
    }

    /// Two-space indentation, one member per line, "key": value; an empty object or array stays `{}` / `[]`.
    static func pretty(_ text: String) -> String {
        let compact = Array(minified(text))
        var out = ""
        var depth = 0
        var inString = false
        var escaped = false
        func newline() { out += "\n" + String(repeating: "  ", count: depth) }
        var i = 0
        while i < compact.count {
            let ch = compact[i]
            if inString {
                out.append(ch)
                if escaped { escaped = false } else if ch == "\\" { escaped = true } else if ch == "\"" { inString = false }
                i += 1
                continue
            }
            switch ch {
            case "\"":
                inString = true
                out.append(ch)
            case "{", "[":
                let close: Character = ch == "{" ? "}" : "]"
                if i + 1 < compact.count, compact[i + 1] == close {
                    out.append(ch)
                    out.append(close)
                    i += 2
                    continue
                }
                out.append(ch)
                depth += 1
                newline()
            case "}", "]":
                depth -= 1
                newline()
                out.append(ch)
            case ",":
                out.append(ch)
                newline()
            case ":":
                out += ": "
            default:
                out.append(ch)
            }
            i += 1
        }
        return out
    }
}
