import Foundation
import Testing
import EmojiKit

/// The README example, compiled with a plain import: only what a host can
/// reach is used here.
@Suite struct PublicAPITests {
    @Test func readmeExample() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("EmojiKitTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let searcher = EmojiSearcher(storage: FileEmojiStorage(directory: dir))
            let rows = searcher.search("thumbs up", limit: 50)
            #expect(rows[0].string == "👍")
            #expect(rows[0].entry.name == "thumbs up")
            #expect(rows[0].entry.category == .smileysAndPeople)
            searcher.recordUse(of: rows[0].string)
            #expect(searcher.variants(of: rows[0].entry) == ["👍", "👍🏻", "👍🏼", "👍🏽", "👍🏾", "👍🏿"])
            searcher.recordUse(of: "👍🏿")
            #expect(searcher.search("thumbs up")[0].string == "👍🏿")
            searcher.setDefaultSkinTone(.medium)
            #expect(searcher.search("thumbs up")[0].string == "👍🏽")
            #expect(searcher.search("").first?.string == "👍🏽")
            #expect(searcher.recents(limit: 30).count == 1)
            #expect(searcher.frequentlyUsed(limit: 30).count == 1)
            searcher.forgetUse(of: "👍")
            searcher.clearHistory()
            #expect(searcher.persistenceError == nil)
            #expect(EmojiIndex.bundled.entries(in: .keyboard).contains { $0.string == "⌘" })
        }
    }
}
