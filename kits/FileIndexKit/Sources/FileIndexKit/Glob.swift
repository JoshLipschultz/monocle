import Foundation

/// A compiled glob pattern.
///
/// Syntax: `*` any run of characters inside one path component, `**` any run including `/`,
/// `**/` zero or more whole directories, `?` one character (not `/`), `[abc]` `[a-z]` `[!a]`
/// character classes, `\x` a literal `x`. Matching is ASCII case-insensitive.
/// A malformed class (unclosed `[`) is taken literally; no input can make compilation fail.
///
/// Cost: matching is iterative with at most two backtrack points, O(pattern x candidate) in the
/// worst case and allocation-free.
public struct GlobPattern: Sendable, Equatable {
    enum Token: Sendable, Equatable {
        case literal(UInt8)             // already ASCII-lowercased
        case one                        // ?
        case star                       // *
        case doubleStar                 // **
        case directories                // **/  (zero or more whole components)
        case oneOf([ClosedRange<UInt32>], negated: Bool)
    }

    public let source: String
    /// True when the pattern contains `/` and is therefore matched against the root-relative
    /// path instead of the bare name.
    public let matchesPath: Bool
    let tokens: [Token]

    public init(_ pattern: String) {
        source = pattern
        var text = Array(pattern.utf8)
        // A leading "/" only anchors at the root (path patterns are always anchored);
        // a trailing "/" is noise because excluding a directory excludes its subtree.
        var hadSlash = text.contains(UInt8(ascii: "/"))
        while text.count > 1, text.last == UInt8(ascii: "/") { text.removeLast() }
        if text.first == UInt8(ascii: "/") { text.removeFirst(); hadSlash = true }
        matchesPath = hadSlash
        var out: [Token] = []
        var i = 0
        let n = text.count
        while i < n {
            let c = text[i]
            switch c {
            case UInt8(ascii: "\\"):
                if i + 1 < n { out.append(.literal(asciiLower(text[i + 1]))); i += 2 }
                else { out.append(.literal(c)); i += 1 }
            case UInt8(ascii: "?"):
                out.append(.one); i += 1
            case UInt8(ascii: "*"):
                var j = i
                while j < n, text[j] == UInt8(ascii: "*") { j += 1 }
                if j - i >= 2 {
                    let atComponentStart = i == 0 || text[i - 1] == UInt8(ascii: "/")
                    if atComponentStart, j < n, text[j] == UInt8(ascii: "/") {
                        out.append(.directories); j += 1
                    } else {
                        out.append(.doubleStar)
                    }
                } else {
                    out.append(.star)
                }
                i = j
            case UInt8(ascii: "["):
                if let (token, next) = GlobPattern.parseClass(text, from: i) {
                    out.append(token); i = next
                } else {
                    out.append(.literal(c)); i += 1
                }
            default:
                out.append(.literal(asciiLower(c))); i += 1
            }
        }
        tokens = out
    }

    private static func parseClass(_ text: [UInt8], from start: Int) -> (Token, Int)? {
        var i = start + 1
        let n = text.count
        var negated = false
        if i < n, text[i] == UInt8(ascii: "!") || text[i] == UInt8(ascii: "^") { negated = true; i += 1 }
        var ranges: [ClosedRange<UInt32>] = []
        var first = true
        while i < n {
            if text[i] == UInt8(ascii: "]"), !first {
                return (.oneOf(ranges, negated: negated), i + 1)
            }
            first = false
            let (lo, loLen) = decodeScalar(text, at: i)
            i += loLen
            if i + 1 < n, text[i] == UInt8(ascii: "-"), text[i + 1] != UInt8(ascii: "]") {
                let (hi, hiLen) = decodeScalar(text, at: i + 1)
                i += 1 + hiLen
                let a = foldScalar(lo), b = foldScalar(hi)
                ranges.append(min(a, b)...max(a, b))
            } else {
                let a = foldScalar(lo)
                ranges.append(a...a)
            }
        }
        return nil // unclosed
    }

    /// Matches a UTF-8 candidate (a name, or a root-relative path for path patterns).
    public func matches(_ candidate: String) -> Bool {
        var copy = candidate
        return copy.withUTF8 { matches($0) }
    }

    /// Allocation-free match over UTF-8 bytes.
    public func matches(_ s: UnsafeBufferPointer<UInt8>) -> Bool {
        let n = s.count
        let slash = UInt8(ascii: "/")
        return tokens.withUnsafeBufferPointer { p -> Bool in
            let m = p.count
            var pi = 0, si = 0
            var starP = -1, starS = 0
            var deepP = -1, deepS = 0, deepWholeComponents = false
            while true {
                if pi < m {
                    switch p[pi] {
                    case .star:
                        starP = pi + 1; starS = si; pi += 1; continue
                    case .doubleStar:
                        deepP = pi + 1; deepS = si; deepWholeComponents = false; starP = -1
                        pi += 1; continue
                    case .directories:
                        deepP = pi + 1; deepS = si; deepWholeComponents = true; starP = -1
                        pi += 1; continue
                    case .literal(let b):
                        if si < n, asciiLower(s[si]) == b { si += 1; pi += 1; continue }
                    case .one:
                        if si < n, s[si] != slash { si += scalarLength(s[si], remaining: n - si); pi += 1; continue }
                    case .oneOf(let ranges, let negated):
                        if si < n, s[si] != slash {
                            let (scalar, len) = decodeScalar(s, at: si)
                            let folded = foldScalar(scalar)
                            var hit = false
                            for r in ranges where r.contains(folded) { hit = true; break }
                            if hit != negated { si += len; pi += 1; continue }
                        }
                    }
                } else if si == n {
                    return true
                }
                // Mismatch: retry from the nearest backtrack point.
                if starP >= 0, starS < n, s[starS] != slash {
                    starS += scalarLength(s[starS], remaining: n - starS)
                    si = starS; pi = starP
                    continue
                }
                if deepP >= 0, deepS < n {
                    if deepWholeComponents {
                        // Advance to just after the next "/".
                        var k = deepS
                        while k < n, s[k] != slash { k += 1 }
                        if k >= n { return false }
                        deepS = k + 1
                    } else {
                        deepS += 1
                    }
                    si = deepS; pi = deepP; starP = -1
                    continue
                }
                return false
            }
        }
    }
}

@inline(__always) func asciiLower(_ b: UInt8) -> UInt8 {
    (b >= 65 && b <= 90) ? b | 0x20 : b
}

@inline(__always) private func foldScalar(_ v: UInt32) -> UInt32 {
    (v >= 65 && v <= 90) ? v | 0x20 : v
}

@inline(__always) private func scalarLength(_ lead: UInt8, remaining: Int) -> Int {
    let len: Int
    if lead < 0x80 { len = 1 } else if lead >= 0xF0 { len = 4 } else if lead >= 0xE0 { len = 3 } else if lead >= 0xC0 { len = 2 } else { len = 1 }
    return min(len, remaining)
}

/// Lenient UTF-8 decode of one scalar; invalid bytes decode as themselves.
private func decodeScalar<C: Collection>(_ s: C, at i: Int) -> (UInt32, Int) where C.Element == UInt8, C.Index == Int {
    let lead = s[i]
    let remaining = s.count - i
    let len = scalarLength(lead, remaining: remaining)
    if len == 1 { return (UInt32(lead), 1) }
    var v = UInt32(lead) & (len == 2 ? 0x1F : len == 3 ? 0x0F : 0x07)
    for k in 1..<len {
        let b = s[i + k]
        if b & 0xC0 != 0x80 { return (UInt32(lead), 1) }
        v = (v << 6) | UInt32(b & 0x3F)
    }
    return (v, len)
}
