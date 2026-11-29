import XCTest
import MonocleCore
import MonocleTestSupport
@testable import MonocleWebSearch

/// A search used recently is listed among the recent items as its engine, never with its terms (SPEC 24).
@MainActor
final class WebSearchRecentItemTests: XCTestCase {
    func testEverySearchIDOfAnEngineGivesTheEngineRow() throws {
        let f = WebSearchFixture()
        defer { f.remove() }
        for key in ["fallback:wikipedia", "keyword:wikipedia", "engine:wikipedia", "recent:wikipedia:cats and dogs"] {
            let item = try XCTUnwrap(f.provider.recentItem(for: ItemID(provider: WebSearchProvider.providerID, key: key)), key)
            XCTAssertEqual(item.id.key, "engine:wikipedia", key)
            XCTAssertEqual(item.title, "Wikipedia")
            XCTAssertEqual(item.subtitle, "Search Wikipedia")
            XCTAssertNotNil(item.scopeEntry, "Tab enters its scope, as on the engine's own row")
            XCTAssertFalse(item.title.contains("cats"))
        }
        XCTAssertNil(f.provider.recentItem(for: ItemID(provider: WebSearchProvider.providerID, key: "url")), "an address is not an engine")
        XCTAssertNil(f.provider.recentItem(for: ItemID(provider: WebSearchProvider.providerID, key: "fallback:nowhere")))
        XCTAssertNil(f.provider.recentItem(for: ItemID(provider: "apps", key: "fallback:wikipedia")))
    }
}
