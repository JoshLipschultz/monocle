import Foundation

/// Decides whether typed text is a web address, and if so which URL it means.
/// Pure string inspection: nothing is resolved, fetched or opened.
///
/// Accepted:
/// - `http://…` / `https://…` with a host (any other scheme is never offered);
/// - `localhost`, an IPv4 address or a bracketed IPv6 address, each with an
///   optional `:port`, path, query and fragment (these get `http://`);
/// - a dotted host whose last label is a known top-level domain or any
///   two-letter (country-code style) label, e.g. `example.com`,
///   `news.ycombinator.com/newest`, `bbc.co.uk` (these get `https://`;
///   `.local`, `.lan`, `.internal`, `.home`, `.test`, `.localhost` get
///   `http://`).
///
/// Deliberately rejected: anything containing whitespace, e-mail addresses,
/// unknown endings (`notes.txt`, `report.pdf`), and endings that are both a
/// TLD and a common file extension (`main.rs`, `readme.md`, `setup.py`,
/// `a.zip`) unless the text also has a `www.` prefix, a port, a path, or
/// three or more labels.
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
        if !sawDotOrColon && input != "localhost" && !input.hasPrefix("localhost/") { return nil }

        // Explicit scheme.
        if let r = input.range(of: "://") {
            let scheme = input[..<r.lowerBound].lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            guard let url = URL(string: input), let host = url.host, !host.isEmpty else { return nil }
            return url
        }

        // Bare host[:port][/path][?query][#fragment].
        let authorityEnd = input.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? input.endIndex
        let authority = input[..<authorityEnd]
        let hasRest = authorityEnd != input.endIndex
        if authority.isEmpty || authority.contains("@") { return nil }

        let host: Substring
        var port: Substring? = nil
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            let inner = authority[authority.index(after: authority.startIndex)..<close]
            guard inner.contains(":"), inner.count >= 2, inner.utf8.allSatisfy({
                ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46)
                    || $0 == UInt8(ascii: ":") || $0 == UInt8(ascii: ".")
            }) else { return nil }
            let after = authority[authority.index(after: close)...]
            if !after.isEmpty {
                guard after.hasPrefix(":") else { return nil }
                port = after.dropFirst()
            }
            guard port.map(isPort) ?? true else { return nil }
            return make("http://", input)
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
        if hostText == "localhost" { return make("http://", input) }

        let labels = hostText.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return nil }
        for label in labels where !isLabel(label) { return nil }

        if labels.count == 4, labels.allSatisfy({ isOctet($0) }) { return make("http://", input) }

        let tld = String(labels[labels.count - 1])
        guard tld.utf8.allSatisfy({ $0 >= 0x61 && $0 <= 0x7A }) || tld.hasPrefix("xn--") else { return nil }
        if localTLDs.contains(tld) { return make("http://", input) }

        let strongSignal = hasRest || port != nil || labels.count >= 3
        if ambiguousTLDs.contains(tld) {
            return strongSignal ? make("https://", input) : nil
        }
        if tld.utf8.count == 2 || knownTLDs.contains(tld) || tld.hasPrefix("xn--") {
            return make("https://", input)
        }
        return nil
    }

    private static func make(_ scheme: String, _ input: String) -> URL? {
        guard let url = URL(string: scheme + input), let host = url.host, !host.isEmpty else { return nil }
        return url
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

    private static func isLabel(_ s: Substring) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 63, !s.hasPrefix("-"), !s.hasSuffix("-") else { return false }
        for scalar in s.unicodeScalars {
            if scalar.isASCII {
                let v = scalar.value
                let ok = (v >= 0x61 && v <= 0x7A) || (v >= 0x30 && v <= 0x39) || v == 0x2D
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
    ]

    /// Common generic TLDs (two-letter endings are accepted without a list).
    static let knownTLDs: Set<String> = [
        "com", "org", "net", "edu", "gov", "mil", "int", "info", "biz", "name", "pro", "mobi",
        "dev", "app", "xyz", "tech", "online", "site", "store", "shop", "blog", "cloud", "page",
        "wiki", "news", "live", "design", "studio", "world", "today", "space", "club", "link",
        "click", "art", "agency", "systems", "network", "software", "tools", "zone", "email",
        "group", "company", "digital", "media", "social", "video", "games", "finance", "bank",
        "health", "law", "science", "academy", "education", "institute", "museum", "travel",
        "jobs", "aero", "coop", "cat", "asia", "tel", "post", "top", "vip", "icu", "fun", "run",
        "work", "works", "one", "plus", "team", "codes", "guru", "life", "land", "earth", "eco",
        "global", "city", "nyc", "london", "berlin", "paris", "tokyo", "swiss", "google",
        "apple", "foundation", "community", "chat", "money", "photos", "pics", "music", "film",
        "house", "garden", "cafe", "bar", "pub", "wine", "beer", "pizza", "fit", "bike", "auto",
        "car", "cars", "audio", "fm", "tv", "io", "ai", "co", "me", "onion",
    ]
}
