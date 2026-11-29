import XCTest
import FileIndexKit
import MonocleCore
import MonocleTestSupport
@testable import MonocleFiles

/// Repro: include ~/foo and exclude ~/foo/bar, in either order, with real FSEvents; nothing at
/// any depth under ~/foo/bar may be found, then or later.
@MainActor
final class ExclusionOrderReproTests: XCTestCase {
    private var fixtures: [FilesFixture] = []
    override func tearDown() async throws { for f in fixtures { f.cleanUp() }; fixtures = [] }

    private func make(folders: [String], excluded: [String] = []) async -> FilesFixture {
        let home = TempHome("monocle-excl-repro")
        home.file("Foo/keep-zq.txt")
        home.file("Foo/Bar Baz/top-zq.txt")
        home.file("Foo/Bar Baz/Deep/er/deep-zq.txt")
        let f = FilesFixture(home: home, folders: folders, events: .real)
        fixtures.append(f)
        if !excluded.isEmpty { f.store.update { $0.exclusions.excludedFolders = excluded } }
        await f.start()
        return f
    }
    private func settle(_ f: FilesFixture) async {
        await f.provider.settle(); await f.provider.countsSettled(); await f.provider.lifecycleSettled()
    }
    private func check(_ f: FilesFixture, _ label: String) async {
        XCTAssertEqual(f.titles("zq").sorted(), ["keep-zq.txt"], label)
        f.home.file("Foo/Bar Baz/Deep/er/later-zq.txt")
        f.home.file("Foo/Bar Baz/new/sub/later2-zq.txt")
        f.home.file("Foo/later-keep-zq.txt")
        let arrived = await f.eventually { f.titles("later-keep") == ["later-keep-zq.txt"] }
        XCTAssertTrue(arrived, label)
        XCTAssertEqual(f.titles("zq").sorted(), ["keep-zq.txt", "later-keep-zq.txt"], label + " after events")
        await f.relaunch()
        XCTAssertEqual(f.titles("zq").sorted(), ["keep-zq.txt", "later-keep-zq.txt"], label + " after relaunch")
    }

    func testExcludedAtLaunch() async {
        let f = await make(folders: ["~/Foo"], excluded: ["~/Foo/Bar Baz"])
        await check(f, "excluded at launch")
    }
    func testIncludeThenExclude() async {
        let f = await make(folders: ["~/Foo"])
        f.store.update { $0.exclusions.excludedFolders = ["~/Foo/Bar Baz"] }
        await settle(f)
        await check(f, "include then exclude")
    }
    func testExcludeThenInclude() async {
        let f = await make(folders: ["~/Documents"], excluded: ["~/Foo/Bar Baz"])
        f.store.update { $0.indexedFolders.append("~/Foo") }
        await settle(f)
        await check(f, "exclude then include")
    }
    func testBothInOneChange() async {
        let f = await make(folders: ["~/Documents"])
        f.store.update { $0.indexedFolders.append("~/Foo"); $0.exclusions.excludedFolders = ["~/Foo/Bar Baz"] }
        await settle(f)
        await check(f, "both at once")
    }
    func testExcludedWithTrailingSlashAndAbsolute() async {
        let f = await make(folders: ["~/Foo"])
        f.store.update { $0.exclusions.excludedFolders = [f.home.path + "/Foo/Bar Baz/"] }
        await settle(f)
        await check(f, "absolute, trailing slash")
    }
}
