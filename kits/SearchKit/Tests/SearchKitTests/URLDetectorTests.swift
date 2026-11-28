import Foundation
import Testing
@testable import SearchKit

@Suite struct URLDetectorTests {
    @Test(arguments: [
        ("example.com", "https://example.com"),
        ("Example.COM", "https://Example.COM"),
        ("www.example.com", "https://www.example.com"),
        ("example.com/", "https://example.com/"),
        ("example.com/a/b?c=d#e", "https://example.com/a/b?c=d#e"),
        ("example.com:8443/x", "https://example.com:8443/x"),
        ("bbc.co.uk", "https://bbc.co.uk"),
        ("news.ycombinator.com/newest", "https://news.ycombinator.com/newest"),
        ("claude.ai", "https://claude.ai"),
        ("github.io", "https://github.io"),
        ("example.com.", "https://example.com."),
        ("https://example.com", "https://example.com"),
        ("HTTP://example.com/a b".replacingOccurrences(of: " ", with: "%20"), "http://example.com/a%20b"),   // scheme lowercased, rest as typed
        ("http://localhost", "http://localhost"),
        ("https://user:pw@example.com:1/x?y#z", "https://user:pw@example.com:1/x?y#z"),
        ("localhost", "http://localhost"),
        ("localhost:3000", "http://localhost:3000"),
        ("localhost:3000/api/v1?x=1", "http://localhost:3000/api/v1?x=1"),
        ("localhost/admin", "http://localhost/admin"),
        ("LOCALHOST:80", "http://LOCALHOST:80"),
        ("127.0.0.1", "http://127.0.0.1"),
        ("192.168.1.1:8080/status", "http://192.168.1.1:8080/status"),
        ("[::1]", "http://[::1]"),
        ("[::1]:8080/x", "http://[::1]:8080/x"),
        ("nas.local", "http://nas.local"),
        ("printer.lan:631", "http://printer.lan:631"),
        ("app.test/login", "http://app.test/login"),
        ("readme.md/", "https://readme.md/"),
        ("www.crates.rs", "https://www.crates.rs"),
        ("docs.rs/serde", "https://docs.rs/serde"),
        ("www.a.b.sh", "https://www.a.b.sh"),
        ("a.b.sh:8080", "https://a.b.sh:8080"),
    ])
    func detects(_ input: String, _ expected: String) {
        #expect(URLDetector.detect(input)?.absoluteString == expected)
    }

    @Test(arguments: [
        "", " ", "cats", "w cats", "example.com cats", "example .com", "hello world.com x",
        "readme.md", "main.rs", "setup.py", "build.sh", "lib.so", "archive.zip", "clip.mov", "index.js", "a.b.sh",
        "notes.txt", "report.pdf", "photo.jpeg", "App.swift", "data.json",
        "1.5", "3.14159", "2.5e3", "1.2.3", "v1.2", "1.2.3.4.5", "256.1.1.1", "1.2.3.999",
        "e.g", "i.e.", ".com", "example.", "a..com", "-a.com", "a-.com", "exa_mple.com",
        "me@example.com", "mailto:me@example.com",
        "ftp://example.com", "file:///etc/hosts", "claude://chat", "googlegemini://x", "javascript:alert(1)",
        "https://", "http:///x", "://example.com",
        "localhost:", "localhost:abc", "localhost:0", "localhost:65536", "localhost:123456", "localhosts",
        "example.com:port", "foo:8080", "time:30", "a:b:c.com",
        "[::1", "[]", "[zz::1]", "[::1]8080", "[1]",
        "example.c", "example.123", "x.thisisnotatld",
    ])
    func rejects(_ input: String) {
        #expect(URLDetector.detect(input) == nil, "\(input)")
    }

    @Test func rejectsUnicodeWhitespaceAndOverlongInput() {
        #expect(URLDetector.detect("example.com\u{00A0}x") == nil)
        #expect(URLDetector.detect("example.com\u{3000}") == nil)
        #expect(URLDetector.detect("example.com/" + String(repeating: "a", count: 3000)) == nil)
        #expect(URLDetector.detect(String(repeating: "a", count: 64) + ".com") == nil)
        #expect(URLDetector.detect(String(repeating: "a", count: 63) + ".com") != nil)
    }

    @Test func internationalDomain() {
        // Foundation converts the host to punycode; the exact form is its business,
        // we only require that a URL with a host comes back and stays https.
        let url = URLDetector.detect("bücher.de")
        #expect(url?.scheme == "https")
        #expect(url?.host?.isEmpty == false)
        print("IDN: bücher.de ->", url?.absoluteString ?? "nil")
    }

    @Test func neverCrashesOnGarbage() {
        var rng = SystemRandomNumberGenerator()
        // Scheme letters in both cases, so the explicit-scheme branch is reached.
        let alphabet = Array("abhtpsHTPS.:/?#[]@%-_ 1é日\u{0}\u{301}{}\\\"")
        for i in 0..<5000 {
            let n = Int.random(in: 0...12, using: &rng)
            var s = String((0..<n).map { _ in alphabet.randomElement(using: &rng)! })
            // Random text almost never spells a scheme, so a third of the
            // strings are given one (in mixed case).
            if i % 3 == 0 { s = ["http://", "HTTPS://", "hTTp://", "https://["].randomElement(using: &rng)! + s }
            if let url = URLDetector.detect(s) {
                #expect(url.scheme == "http" || url.scheme == "https", "\(s.debugDescription)")
                #expect(url.host?.isEmpty == false, "\(s.debugDescription)")
            }
        }
    }
}
