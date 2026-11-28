import Foundation
import XCTest
@testable import FileIndexKit

final class CrawlerTests: XCTestCase {
    func makeMixedTree() -> TempDir {
        let t = TempDir("crawl")
        t.file("a.txt", "hello")
        t.file("docs/readme.md", "12345678")
        t.file("docs/deep/er/note.txt")
        t.file(".hidden/secret.txt")
        t.file("docs/.DS_Store")
        t.file("proj/node_modules/pkg/index.js")
        t.file("proj/.git/HEAD")
        t.file("proj/build/out.o")
        t.file("proj/src/main.swift")
        t.file("My.app/Contents/Info.plist")
        t.file("Photos.photoslibrary/database/db.sqlite")
        t.dir("empty")
        t.file("unicode/caf\u{65}\u{301}.txt")
        t.file("unicode/日本語.txt")
        symlink(t.p("a.txt"), t.p("link-to-a"))
        symlink(t.p("docs"), t.p("link-to-docs"))
        return t
    }

    func testBulkCrawlAppliesDefaultRules() {
        let t = makeMixedTree()
        let r = Crawler.crawl(root: t.path, strategy: .bulk)
        XCTAssertEqual(r.rootError, 0)
        let d = r.asDictionary()
        XCTAssertEqual(Set(d.keys), [
            "a.txt", "docs", "docs/readme.md", "docs/deep", "docs/deep/er", "docs/deep/er/note.txt",
            "proj", "proj/src", "proj/src/main.swift", "My.app", "Photos.photoslibrary", "empty",
            "unicode", "unicode/caf\u{65}\u{301}.txt", "unicode/日本語.txt", "link-to-a", "link-to-docs",
        ])
        XCTAssertEqual(d["a.txt"]?.0, .file)
        XCTAssertEqual(d["a.txt"]?.1, 5)
        XCTAssertEqual(d["docs/readme.md"]?.1, 8)
        XCTAssertEqual(d["docs"]?.0, .folder)
        XCTAssertEqual(d["docs"]?.1, 0)
        XCTAssertEqual(d["My.app"]?.0, .package)
        XCTAssertEqual(d["Photos.photoslibrary"]?.0, .package)
        XCTAssertEqual(d["link-to-docs"]?.0, .file, "symlinks are never followed")
    }

    func testNamesAreStoredAsReturnedByTheFileSystem() {
        let t = makeMixedTree()
        let r = Crawler.crawl(root: t.path)
        let names = (0..<r.count).map { Array(r.name(of: $0).utf8) }
        // Decomposed e + combining acute must survive byte for byte.
        XCTAssertTrue(names.contains(Array("caf\u{65}\u{301}.txt".utf8)))
    }

    func testBothStrategiesAgreeWithEachOtherAndWithLstat() {
        let t = makeMixedTree()
        for rules in [ExclusionRules.standard, ExclusionRules.none] {
            let bulk = Crawler.crawl(root: t.path, rules: rules, strategy: .bulk).asDictionary()
            let fts = Crawler.crawl(root: t.path, rules: rules, strategy: .fts).asDictionary()
            XCTAssertEqual(Set(bulk.keys), Set(fts.keys))
            for (path, b) in bulk {
                guard let f = fts[path] else { continue }
                XCTAssertEqual(b.0, f.0, path)
                XCTAssertEqual(b.2, f.2, "mtime \(path)")
                var st = stat()
                XCTAssertEqual(lstat(t.p(path), &st), 0)
                let isLink = (st.st_mode & S_IFMT) == S_IFLNK
                if !isLink {
                    XCTAssertEqual(b.1, f.1, "size \(path)")
                    XCTAssertEqual(b.1, (st.st_mode & S_IFMT) == S_IFDIR ? 0 : UInt64(st.st_size), "size vs lstat \(path)")
                }
                XCTAssertEqual(b.2, Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec))
                XCTAssertEqual(b.0 == .file, (st.st_mode & S_IFMT) != S_IFDIR, path)
            }
        }
        // With no rules the crawl equals a plain recursive enumeration.
        let all = Crawler.crawl(root: t.path, rules: .none).relativePaths
        let e = FileManager.default.enumerator(atPath: t.path)!
        var expected = Set<String>()
        while let x = e.nextObject() as? String { expected.insert(x) }
        // FileManager's enumerator follows nothing and reports every entry.
        XCTAssertEqual(all.map { $0.precomposedStringWithCanonicalMapping }.sorted(),
                       expected.map { $0.precomposedStringWithCanonicalMapping }.sorted())
    }

    func testBundleBitMakesAPackage() {
        let t = TempDir("bundle")
        t.file("Plain/inner.txt")
        t.file("Bundled/inner.txt")
        var info = [UInt8](repeating: 0, count: 32)
        info[8] = 0x20 // kHasBundle = 0x2000, big-endian at offset 8
        XCTAssertEqual(setxattr(t.p("Bundled"), "com.apple.FinderInfo", &info, 32, 0, 0), 0)
        for strategy in CrawlStrategy.allCases {
            let d = Crawler.crawl(root: t.path, strategy: strategy).asDictionary()
            XCTAssertEqual(d["Bundled"]?.0, .package, "\(strategy)")
            XCTAssertNil(d["Bundled/inner.txt"], "\(strategy)")
            XCTAssertEqual(d["Plain"]?.0, .folder)
            XCTAssertNotNil(d["Plain/inner.txt"])
            var rules = ExclusionRules.standard
            rules.honorBundleBit = false
            let d2 = Crawler.crawl(root: t.path, rules: rules, strategy: strategy).asDictionary()
            XCTAssertEqual(d2["Bundled"]?.0, .folder)
            XCTAssertNotNil(d2["Bundled/inner.txt"])
        }
    }

    func testHiddenFlagIsHonoured() {
        let t = TempDir("hidden")
        t.file("visible.txt")
        t.file("flagged.txt")
        XCTAssertEqual(chflags(t.p("flagged.txt"), UInt32(UF_HIDDEN)), 0)
        for strategy in CrawlStrategy.allCases {
            XCTAssertEqual(Crawler.crawl(root: t.path, strategy: strategy).relativePaths, ["visible.txt"])
            XCTAssertEqual(Crawler.crawl(root: t.path, rules: .none, strategy: strategy).relativePaths, ["visible.txt", "flagged.txt"])
        }
    }

    func testMissingRootAndFileRoot() {
        let t = TempDir("missing")
        t.file("f.txt")
        for strategy in CrawlStrategy.allCases {
            let r = Crawler.crawl(root: t.p("nope"), strategy: strategy)
            XCTAssertEqual(r.rootError, ENOENT, "\(strategy)")
            XCTAssertEqual(r.count, 0)
            XCTAssertFalse(r.accessDenied)
            let r2 = Crawler.crawl(root: t.p("f.txt"), strategy: strategy)
            XCTAssertEqual(r2.rootError, ENOTDIR, "\(strategy)")
        }
    }

    func testAccessDeniedRootAndSubdirectory() throws {
        try XCTSkipIf(getuid() == 0, "root ignores permissions")
        let t = TempDir("denied")
        t.file("locked/inner.txt")
        t.file("open/ok.txt")
        chmod(t.p("locked"), 0)
        defer { chmod(t.p("locked"), 0o755) }
        for strategy in CrawlStrategy.allCases {
            let r = Crawler.crawl(root: t.path, strategy: strategy)
            XCTAssertEqual(r.rootError, 0)
            XCTAssertEqual(r.relativePaths, ["locked", "open", "open/ok.txt"], "\(strategy)")
            XCTAssertEqual(r.unreadableDirectoryCount, 1, "\(strategy)")
            let denied = Crawler.crawl(root: t.p("locked"), strategy: strategy)
            XCTAssertTrue(denied.accessDenied, "\(strategy) errno \(denied.rootError)")
            XCTAssertEqual(denied.count, 0)
        }
    }

    func testCancellationStopsEarly() {
        let t = TempDir("cancel")
        generateTree(at: t.path, targetEntries: 3_000)
        for strategy in CrawlStrategy.allCases {
            let flag = CancellationFlag()
            var calls = 0
            let r = Crawler.crawl(root: t.path, rules: .none, strategy: strategy, cancellation: flag) { _ in
                calls += 1
                if calls == 3 { flag.cancel() }
            }
            XCTAssertTrue(r.wasCancelled, "\(strategy)")
            XCTAssertLessThan(r.count, 3_000)
            // Whatever was collected is still a consistent table.
            for i in 0..<r.count { XCTAssertTrue(r.path(of: i).hasPrefix(t.path + "/")) }
        }
    }

    func testMultipleRootsAndNestedRoots() {
        let t = TempDir("roots")
        t.file("A/one.txt")
        t.file("A/inner/two.txt")
        t.file("B/three.txt")
        let results = Crawler.crawl(roots: [t.p("A"), t.p("B"), t.p("A/inner")])
        XCTAssertEqual(results.map(\.rootPath), [t.p("A"), t.p("B"), t.p("A/inner")])
        XCTAssertEqual(results[0].relativePaths, ["one.txt"], "nested root belongs to the inner root")
        XCTAssertEqual(results[1].relativePaths, ["three.txt"])
        XCTAssertEqual(results[2].relativePaths, ["two.txt"])
    }

    func testLongAndOddNames() {
        let t = TempDir("names")
        let long = String(repeating: "n", count: 250) + ".txt"
        t.file(long)
        t.file("with space & symbols !@#$%^()[]{}.txt")
        t.file("emoji-🧐.txt")
        t.file("trailing.dot.")
        for strategy in CrawlStrategy.allCases {
            XCTAssertEqual(Crawler.crawl(root: t.path, strategy: strategy).relativePaths,
                           [long, "with space & symbols !@#$%^()[]{}.txt", "emoji-🧐.txt", "trailing.dot."])
        }
    }
}
