import Foundation

/// Decides whether typed text is a web address, and if so which URL it means.
/// Pure string inspection: nothing is resolved, fetched or opened.
///
/// Accepted:
/// - `http://…` / `https://…` with a well-formed host and port (a single
///   label such as `http://intranet` is fine, and so is an underscore in a
///   label, `http://my_service:8080`; any other scheme is never offered).
///   The scheme is lowercased in the result; the rest is kept as typed;
/// - `localhost` (any case), an IPv4 address or a bracketed IPv6 address,
///   each with an optional `:port`, path, query and fragment (these get
///   `http://`). A bracketed host must be a real IPv6 address: at most one
///   `::`, 1-4 hex digits per group, eight groups (fewer with `::`), and
///   optionally a dotted quad as the last two groups;
/// - a dotted host whose last label is a known top-level domain or any
///   two-letter (country-code style) label, e.g. `example.com`,
///   `news.ycombinator.com/newest`, `bbc.co.uk` (these get `https://`;
///   `.local`, `.lan`, `.internal`, `.home`, `.test`, `.localhost` get
///   `http://`).
///
/// Deliberately rejected: anything containing whitespace, e-mail addresses,
/// out-of-range ports and IPv4 octets, unknown endings (`notes.txt`,
/// `report.pdf`), and endings that are both a TLD and a common file or bundle
/// extension (`main.rs`, `readme.md`, `setup.py`, `a.zip`, `Safari.app`,
/// `archive.tar.gz`) unless the text also has a scheme, a `www.` prefix, a
/// port or a path. So `cash.app` needs `www.cash.app`, `cash.app/` or
/// `https://cash.app`: in a file launcher the bundle name is the likelier
/// meaning.
///
/// Cost: one pass over the bytes plus, on a match, one string concatenation
/// and one `URL(string:)`. Non-matches (the usual case while typing) return
/// before any allocation for ASCII input without dots/colons.
public enum URLDetector {
    public static func detect(_ input: String) -> URL? {
        // Reject fast: empty, too long, whitespace/control, and note structure.
        var count = 0
        var sawDotOrColon = false
        var ascii = true
        for b in input.utf8 {
            if b <= 0x20 || b == 0x7F { return nil }
            if b == UInt8(ascii: ".") || b == UInt8(ascii: ":") { sawDotOrColon = true }
            if b >= 0x80 { ascii = false }
            count += 1
            if count > 2048 { return nil }
        }
        if count == 0 { return nil }
        if !ascii {
            for scalar in input.unicodeScalars where scalar.properties.isWhitespace { return nil }
        }
        if !sawDotOrColon && !isBareLocalhost(input.utf8) { return nil }

        // Explicit scheme: only when the text *starts* with scheme characters
        // followed by "://". A "://" further along ("example.com/?next=https://x")
        // belongs to the path or query of a scheme-less address.
        var explicitScheme = false
        var prefix = ""
        var rest = Substring(input)
        if let r = input.range(of: "://") {
            let scheme = input[..<r.lowerBound]
            let isScheme = !scheme.isEmpty && scheme.utf8.allSatisfy {
                ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39)
                    || $0 == 0x2B || $0 == 0x2D || $0 == 0x2E
            }
            if isScheme {
                let lower = scheme.lowercased()
                guard lower == "http" || lower == "https" else { return nil }
                explicitScheme = true
                prefix = lower == "http" ? "http://" : "https://"
                rest = input[r.upperBound...]
            }
        }

        // host[:port][/path][?query][#fragment]
        let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        var authority = rest[..<authorityEnd]
        let hasRest = authorityEnd != rest.endIndex
        if explicitScheme, let at = authority.lastIndex(of: "@") {
            authority = authority[authority.index(after: at)...]   // user info
        }
        if authority.isEmpty || authority.contains("@") { return nil }

        let host: Substring
        var port: Substring? = nil
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            let inner = authority[authority.index(after: authority.startIndex)..<close]
            guard isIPv6(inner) else { return nil }
            let after = authority[authority.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":") else { return nil }
                port = after.dropFirst()
            }
            guard port.map(isPort) ?? true else { return nil }
            return explicitScheme ? make(prefix, rest) : make("http://", rest)
        } else if let colon = authority.lastIndex(of: ":") {
            host = authority[..<colon]
            port = authority[authority.index(after: colon)...]
            if host.contains(":") { return nil }
        } else {
            host = authority
        }
        if let port, !isPort(port) { return nil }

        var hostText = host.lowercased()
        if hostText.hasSuffix(".") { hostText.removeLast() }
        if hostText.isEmpty { return nil }
        if !explicitScheme, hostText == "localhost" { return make("http://", rest) }

        // An underscore is not legal in a registered domain name, but real
        // hosts have one (old S3 buckets, Compose service names, intranet
        // machines). With a scheme the intent is settled, so it is allowed;
        // bare text such as `my_file.py` stays a non-address.
        let labels = hostText.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels where !isLabel(label, allowingUnderscore: explicitScheme) { return nil }
        let lastIsNumeric = labels[labels.count - 1].utf8.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
        let isIPv4 = labels.count == 4 && labels.allSatisfy({ isOctet($0) })

        if explicitScheme {
            // The scheme settles intent, so a single label ("http://intranet")
            // and any ending are fine; the host and port must still be sane.
            if lastIsNumeric && !isIPv4 { return nil }
            return make(prefix, rest)
        }

        guard labels.count >= 2 else { return nil }
        if isIPv4 { return make("http://", rest) }

        let tld = String(labels[labels.count - 1])
        guard tld.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) || tld.hasPrefix("xn--") else { return nil }
        if localTLDs.contains(tld) { return make("http://", rest) }

        if ambiguousTLDs.contains(tld) {
            // File names have several dots too ("archive.tar.gz"), so extra
            // labels are not evidence; `www.`, a port or a path is.
            let strongSignal = hasRest || port != nil || labels[0] == "www"
            return strongSignal ? make("https://", rest) : nil
        }
        if tld.utf8.count == 2 || knownTLDs.contains(tld) || tld.hasPrefix("xn--") {
            return make("https://", rest)
        }
        return nil
    }

    private static func make(_ scheme: String, _ rest: Substring) -> URL? {
        guard let url = URL(string: scheme + rest), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// "localhost" in any case, alone or followed by a path, query or
    /// fragment. Byte-wise, so the usual non-match costs no allocation.
    private static func isBareLocalhost(_ utf8: String.UTF8View) -> Bool {
        var expected = "localhost".utf8.makeIterator()
        for b in utf8 {
            guard let e = expected.next() else {
                return b == UInt8(ascii: "/") || b == UInt8(ascii: "?") || b == UInt8(ascii: "#")
            }
            if b | 0x20 != e { return false }
        }
        return expected.next() == nil
    }

    /// The text between the brackets of an IPv6 literal (no zone id).
    static func isIPv6(_ text: Substring) -> Bool {
        let b = Array(text.utf8)
        let n = b.count
        let colon = UInt8(ascii: ":")
        guard n >= 2 else { return false }
        var groups = 0
        var elided = false
        var i = 0
        if b[0] == colon {
            guard b[1] == colon else { return false }
            elided = true
            i = 2
        }
        while i < n {
            var j = i
            while j < n, isHexDigit(b[j]) { j += 1 }
            if j < n, b[j] == UInt8(ascii: ".") {
                // A dotted quad may only be the last 32 bits.
                let quad = String(decoding: b[i...], as: UTF8.self).split(separator: ".", omittingEmptySubsequences: false)
                guard quad.count == 4, quad.allSatisfy({ isOctet($0) }) else { return false }
                groups += 2
                i = n
                break
            }
            guard j > i, j - i <= 4 else { return false }
            groups += 1
            i = j
            if i == n { break }
            guard b[i] == colon else { return false }
            i += 1
            if i == n { return false }          // a single trailing ":"
            if b[i] == colon {
                guard !elided else { return false }
                elided = true
                i += 1
            }
        }
        return elided ? groups <= 7 : groups == 8
    }

    @inline(__always)
    private static func isHexDigit(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x61 && b <= 0x66) || (b >= 0x41 && b <= 0x46)
    }

    private static func isPort(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 5, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let n = Int(s) else { return false }
        return n >= 1 && n <= 65535
    }

    private static func isOctet(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 3, s.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
              let n = Int(s) else { return false }
        return n <= 255
    }

    private static func isLabel(_ s: Substring, allowingUnderscore: Bool) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 63, !s.hasPrefix("-"), !s.hasSuffix("-") else { return false }
        for scalar in s.unicodeScalars {
            if scalar.isASCII {
                let v = scalar.value
                let ok = (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x2D
                    || (allowingUnderscore && v == 0x5F)
                if !ok { return false }
            } else if !(scalar.properties.isAlphabetic || scalar.properties.numericType != nil
                        || scalar.properties.generalCategory == .nonspacingMark
                        || scalar.properties.generalCategory == .spacingMark) {
                return false
            }
        }
        return true
    }

    /// Hosts on these endings are local; plain http is the sensible default.
    static let localTLDs: Set<String> = ["local", "lan", "internal", "home", "test", "localhost"]

    /// Real TLDs that are far more often a file extension when typed bare.
    static let ambiguousTLDs: Set<String> = [
        "md", "py", "rs", "sh", "so", "pl", "ps", "cc", "js", "ts", "cs", "rb", "go", "hs", "kt",
        "vb", "mm", "db", "gz", "xz", "bz", "zip", "mov", "ml", "pm", "st", "sc", "tf", "vi",
        "app", "pub", "mobi",
    ]

    /// Common generic TLDs (two-letter endings are accepted without a list).
    static let knownTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "info", "biz", "name", "pro",
        "dev", "xyz", "tech", "online", "site", "store", "shop", "blog", "cloud", "page",
        "wiki", "news", "live", "design", "studio", "world", "today", "space", "club", "link",
        "click", "art", "agency", "systems", "network", "software", "tools", "zone", "email",
        "group", "company", "digital", "media", "social", "video", "games", "finance", "bank",
        "health", "law", "science", "academy", "education", "institute", "museum", "travel",
        "jobs", "aero", "coop", "cat", "asia", "tel", "post", "top", "vip", "icu", "fun", "run",
        "work", "works", "one", "plus", "team", "codes", "guru", "life", "land", "earth", "eco",
        "global", "city", "nyc", "london", "berlin", "paris", "tokyo", "swiss", "google",
        "apple", "foundation", "community", "chat", "money", "photos", "pics", "music", "film",
        "house", "garden", "cafe", "bar", "wine", "beer", "pizza", "fit", "bike", "auto",
        "car", "cars", "audio", "fm", "tv", "io", "ai", "co", "me", "onion",
    ]
}
