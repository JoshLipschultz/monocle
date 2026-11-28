import Foundation
import XCTest
@testable import FileIndexKit

final class GlobTests: XCTestCase {
    func testBasics() {
        XCTAssertTrue(GlobPattern("*.log").matches("server.log"))
        XCTAssertTrue(GlobPattern("*.log").matches(".log"))
        XCTAssertFalse(GlobPattern("*.log").matches("server.log.gz"))
        XCTAssertTrue(GlobPattern("*.LOG").matches("Server.log"), "ASCII case-insensitive")
        XCTAssertTrue(GlobPattern("draft-??.txt").matches("draft-01.txt"))
        XCTAssertFalse(GlobPattern("draft-??.txt").matches("draft-1.txt"))
        XCTAssertTrue(GlobPattern("").matches(""))
        XCTAssertFalse(GlobPattern("").matches("a"))
        XCTAssertTrue(GlobPattern("*").matches(""))
        XCTAssertTrue(GlobPattern("***").matches("anything/at/all"))
        XCTAssertTrue(GlobPattern("exact").matches("EXACT"))
        XCTAssertFalse(GlobPattern("exact").matches("exactly"))
    }

    func testClasses() {
        XCTAssertTrue(GlobPattern("file[0-9].txt").matches("file7.txt"))
        XCTAssertFalse(GlobPattern("file[0-9].txt").matches("fileX.txt"))
        XCTAssertTrue(GlobPattern("file[!0-9].txt").matches("fileX.txt"))
        XCTAssertFalse(GlobPattern("file[^0-9].txt").matches("file3.txt"))
        XCTAssertTrue(GlobPattern("[abc]x").matches("Bx"))
        XCTAssertTrue(GlobPattern("[]]x").matches("]x"), "] first in a class is literal")
        XCTAssertTrue(GlobPattern("[a-]x").matches("-x"))
        XCTAssertTrue(GlobPattern("[é-ü]").matches("ö"))
        XCTAssertFalse(GlobPattern("[é-ü]").matches("z"))
    }

    func testMalformedPatternsAreLiteralAndNeverCrash() {
        XCTAssertTrue(GlobPattern("[abc").matches("[abc"))
        XCTAssertFalse(GlobPattern("[abc").matches("a"))
        XCTAssertTrue(GlobPattern("[").matches("["))
        XCTAssertTrue(GlobPattern("a\\").matches("a\\"))
        XCTAssertTrue(GlobPattern("\\*").matches("*"))
        XCTAssertFalse(GlobPattern("\\*").matches("x"))
        XCTAssertTrue(GlobPattern("[!").matches("[!"))
        for junk in ["[[[[", "]]]", "\\\\\\", "[a-", "[-", "**[", "?[", String(repeating: "[", count: 500)] {
            _ = GlobPattern(junk).matches("whatever[")
            _ = GlobPattern(junk).matches("")
        }
        // Invalid UTF-8 in the candidate must not trap.
        let bad: [UInt8] = [0xFF, 0xC3, 0x28, 0xE2, 0x82]
        bad.withUnsafeBufferPointer { b in
            _ = GlobPattern("?*[a-z]").matches(b)
            _ = GlobPattern("????").matches(b)
        }
    }

    func testUnicode() {
        XCTAssertTrue(GlobPattern("?.txt").matches("é.txt"), "? is one character, not one byte")
        XCTAssertTrue(GlobPattern("日*").matches("日本語.txt"))
        XCTAssertTrue(GlobPattern("*🧐*").matches("a🧐b"))
    }

    func testPathPatterns() {
        XCTAssertTrue(GlobPattern("docs/*.md").matchesPath)
        XCTAssertFalse(GlobPattern("*.md").matchesPath)
        XCTAssertTrue(GlobPattern("docs/*.md").matches("docs/a.md"))
        XCTAssertFalse(GlobPattern("docs/*.md").matches("docs/sub/a.md"), "* stays inside a component")
        XCTAssertTrue(GlobPattern("docs/**").matches("docs/sub/a.md"))
        XCTAssertTrue(GlobPattern("docs/**/a.md").matches("docs/a.md"), "**/ matches zero directories")
        XCTAssertTrue(GlobPattern("docs/**/a.md").matches("docs/x/y/a.md"))
        XCTAssertFalse(GlobPattern("docs/**/a.md").matches("docs/x/ya.md"))
        XCTAssertTrue(GlobPattern("**/tmp").matches("tmp"))
        XCTAssertTrue(GlobPattern("**/tmp").matches("a/b/tmp"))
        XCTAssertFalse(GlobPattern("**/tmp").matches("a/btmp"))
        XCTAssertTrue(GlobPattern("/top").matchesPath, "leading slash anchors at the root")
        XCTAssertTrue(GlobPattern("/top").matches("top"))
        XCTAssertFalse(GlobPattern("/top").matches("sub/top"))
        XCTAssertTrue(GlobPattern("a/b/").matches("a/b"), "trailing slash ignored")
        XCTAssertFalse(GlobPattern("a/?").matches("a//"))
        XCTAssertTrue(GlobPattern("a/**/b/*.c").matches("a/x/y/b/z.c"))
        XCTAssertFalse(GlobPattern("a/**/b/*.c").matches("a/x/y/b/q/z.c"))
    }

    func testPathologicalPatternIsNotExponential() {
        let pattern = GlobPattern("a*a*a*a*a*a*a*a*a*a*a*a*b")
        let candidate = String(repeating: "a", count: 4_000)
        let ms = measureMilliseconds { XCTAssertFalse(pattern.matches(candidate)) }
        print(String(format: "[bench] pathological glob on 4000 bytes: %.2f ms", ms))
        XCTAssertLessThan(ms, 2_000)
        let deep = GlobPattern("**/a*/**/a*/**/b")
        let path = Array(repeating: "aaaa", count: 300).joined(separator: "/")
        XCTAssertFalse(deep.matches(path))
    }
}

final class RulesTests: XCTestCase {
    private func classify(_ rules: ExclusionRules, _ name: String, dir: Bool, flags: UInt32 = 0, bundle: Bool = false, under: String = "") -> Classification {
        let compiled = CompiledRules(rules)
        var scratch: [UInt8] = []
        var n = name, u = under
        return n.withUTF8 { nb in u.withUTF8 { ub in
            compiled.classify(name: nb, isDirectory: dir, bsdFlags: flags, hasBundleBit: bundle, directoryRelativePath: ub, scratch: &scratch)
        } }
    }

    func testDefaults() {
        let r = ExclusionRules.standard
        XCTAssertEqual(classify(r, "a.txt", dir: false), .file)
        XCTAssertEqual(classify(r, ".hidden", dir: false), .skip)
        XCTAssertEqual(classify(r, ".config", dir: true), .skip)
        XCTAssertEqual(classify(r, "visible", dir: false, flags: UInt32(UF_HIDDEN)), .skip)
        XCTAssertEqual(classify(r, "src", dir: true), .folder)
        for name in ["node_modules", ".git", "build", "target", "venv", "DerivedData", "Pods", "__pycache__", "dist", "site-packages"] {
            XCTAssertEqual(classify(r, name, dir: true), .skip, name)
        }
        XCTAssertEqual(classify(r, "build", dir: false), .file, "skip names apply to directories only")
        XCTAssertEqual(classify(r, "Build", dir: true), .folder, "skip names are case-sensitive")
        XCTAssertEqual(classify(r, "Safari.app", dir: true), .package)
        XCTAssertEqual(classify(r, "Safari.APP", dir: true), .package)
        XCTAssertEqual(classify(r, "Library.photoslibrary", dir: true), .package)
        XCTAssertEqual(classify(r, "notes.app", dir: false), .file, "a file with a package extension is a file")
        XCTAssertEqual(classify(r, "Odd", dir: true, bundle: true), .package)
        XCTAssertEqual(classify(r, ".app", dir: true), .skip)
        XCTAssertEqual(classify(r, "app", dir: true), .folder)
        XCTAssertEqual(classify(r, "trailing.", dir: true), .folder)
    }

    func testNoRules() {
        let r = ExclusionRules.none
        XCTAssertEqual(classify(r, ".git", dir: true), .folder)
        XCTAssertEqual(classify(r, "X.app", dir: true, bundle: true), .folder)
        XCTAssertEqual(classify(r, ".x", dir: false, flags: UInt32(UF_HIDDEN)), .file)
    }

    func testGlobsNameAndPath() {
        var r = ExclusionRules.standard
        r.globPatterns = ["*.log", "tmp-*", "docs/**/draft*", "/only-top", "", "[unclosed"]
        XCTAssertEqual(classify(r, "x.log", dir: false, under: "any/where"), .skip)
        XCTAssertEqual(classify(r, "tmp-123", dir: true), .skip)
        XCTAssertEqual(classify(r, "draft1.md", dir: false, under: "docs/a/b"), .skip)
        XCTAssertEqual(classify(r, "draft1.md", dir: false, under: "docs"), .skip)
        XCTAssertEqual(classify(r, "draft1.md", dir: false, under: "other"), .file)
        XCTAssertEqual(classify(r, "only-top", dir: true, under: ""), .skip)
        XCTAssertEqual(classify(r, "only-top", dir: true, under: "sub"), .folder)
        XCTAssertEqual(classify(r, "[unclosed", dir: false), .skip)
        XCTAssertEqual(classify(r, "normal.txt", dir: false), .file)
    }

    func testOverrides() {
        let base = ExclusionRules.standard
        let o = RuleOverrides(
            skipHidden: false, addedPackageExtensions: ["zzz"], removedPackageExtensions: ["app"],
            addedSkippedDirectoryNames: ["scratch"], removedSkippedDirectoryNames: ["build"],
            addedGlobPatterns: ["*.tmp"], removedGlobPatterns: ["*.log"])
        var withLog = base
        withLog.globPatterns = ["*.log"]
        let r = withLog.applying(o)
        XCTAssertEqual(classify(r, ".dotfile", dir: false), .file)
        XCTAssertEqual(classify(r, "build", dir: true), .folder)
        XCTAssertEqual(classify(r, "scratch", dir: true), .skip)
        XCTAssertEqual(classify(r, "X.zzz", dir: true), .package)
        XCTAssertEqual(classify(r, "X.app", dir: true), .folder)
        XCTAssertEqual(classify(r, "a.tmp", dir: false), .skip)
        XCTAssertEqual(classify(r, "a.log", dir: false), .file)
        XCTAssertEqual(base.applying(nil), base)
        XCTAssertNotEqual(base.fingerprint, r.fingerprint)
        XCTAssertEqual(base.fingerprint, ExclusionRules.standard.fingerprint)
    }

    func testRulesAreCodableData() throws {
        var r = ExclusionRules.standard
        r.globPatterns = ["*.log"]
        let config = IndexConfiguration(
            roots: [RootConfiguration(path: "/x", overrides: RuleOverrides(removedSkippedDirectoryNames: ["build"]))], rules: r)
        let data = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(IndexConfiguration.self, from: data), config)
        // Malformed JSON is a thrown error, not a crash.
        XCTAssertThrowsError(try JSONDecoder().decode(IndexConfiguration.self, from: Data("{\"roots\":3}".utf8)))
    }

    func testPackageExtensionEdgeCases() {
        let c = CompiledRules(ExclusionRules(packageExtensions: [".App", "", "x.y"]))
        func has(_ s: String) -> Bool { var s = s; return s.withUTF8 { c.hasPackageExtension($0) } }
        XCTAssertTrue(has("A.app"))
        XCTAssertFalse(has("app"))
        XCTAssertFalse(has(".app"))
        XCTAssertFalse(has("a."))
        XCTAssertFalse(has(""))
        XCTAssertTrue(has("a.b.APP"))
    }
}

final class SearchKeyTests: XCTestCase {
    func testASCII() {
        XCTAssertEqual(SearchKey.make("ReadMe.TXT"), "readme.txt")
        XCTAssertEqual(SearchKey.make(""), "")
        XCTAssertEqual(SearchKey.make("already lower 123_-."), "already lower 123_-.")
    }

    func testNormalisationAndFolding() {
        let composed = "Caf\u{E9}.txt", decomposed = "Cafe\u{301}.txt"
        XCTAssertNotEqual(Array(composed.utf8), Array(decomposed.utf8))
        XCTAssertEqual(Array(SearchKey.make(composed).utf8), Array(SearchKey.make(decomposed).utf8))
        XCTAssertEqual(Array(SearchKey.make(composed).utf8), Array("caf\u{E9}.txt".utf8))
        XCTAssertEqual(SearchKey.make("ÀÉÎÕÜ"), "àéîõü")
        XCTAssertEqual(SearchKey.make("ΑΒΓ"), "αβγ")
        XCTAssertEqual(SearchKey.make("日本語"), "日本語")
        XCTAssertEqual(SearchKey.make("STRASSE"), "strasse")
        // Hangul: decomposed jamo compose to the same key as the precomposed syllable.
        XCTAssertEqual(Array(SearchKey.make("\u{1112}\u{1161}\u{11AB}").utf8), Array(SearchKey.make("\u{D55C}").utf8))
        // Idempotent.
        for s in ["Caf\u{E9}", "İstanbul", "ǅ", "ß", "ﬁle", "Å"] {
            let once = SearchKey.make(s)
            XCTAssertEqual(Array(SearchKey.make(once).utf8), Array(once.utf8), s)
        }
    }

    func testByteAPIAgreesWithStringAPI() {
        var out: [UInt8] = []
        for s in ["Plain.TXT", "Cafe\u{301}", "日本語", "", "MiXeD-Ünïcode"] {
            out.removeAll()
            var copy = s
            let n = copy.withUTF8 { SearchKey.append(nameBytes: $0, to: &out) }
            XCTAssertEqual(n, out.count)
            XCTAssertEqual(out, Array(SearchKey.make(s).utf8), s)
        }
        // Invalid UTF-8 is repaired, not trapped on.
        let bad: [UInt8] = [0x41, 0xFF, 0xC3]
        out.removeAll()
        bad.withUnsafeBufferPointer { _ = SearchKey.append(nameBytes: $0, to: &out) }
        XCTAssertFalse(out.isEmpty)
    }
}
