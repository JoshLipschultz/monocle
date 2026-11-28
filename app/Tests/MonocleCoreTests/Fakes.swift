import Foundation
@_exported import MonocleTestSupport
@testable import MonocleCore

/// A provider over a fixed list of names, using the real engine. Ids are "provider:name".
@MainActor
final class FakeIndexProvider: Provider {
    let id: ProviderID
    let kind: ItemKind
    var names: [String]
    var engine: MatchEngine
    var hits: [Hit] = []
    var keywords: [ProviderKeyword] = []
    var queries: [Query] = []

    init(id: ProviderID, kind: ItemKind, config: ScoringConfig, names: [String]) {
        self.id = id
        self.kind = kind
        self.names = names
        self.engine = MatchEngine(config: config, names: names)
    }

    func makeItem(_ name: String) -> Item {
        Item(id: ItemID(provider: id, key: name), kind: kind, title: name, subtitle: "/fixture/\(name)")
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        queries.append(query)
        _ = engine.query(query.text, into: &hits)
        for h in hits { results.append(Candidate(item: makeItem(names[h.id]), score: h.score)) }
    }

    func item(for id: ItemID) -> Item? {
        guard id.provider == self.id, names.contains(id.key) else { return nil }
        return makeItem(id.key)
    }

    /// As an engine-backed provider does it: one slot scored, so an item beyond the top 50 comes back too.
    func candidate(for id: ItemID, query: Query) -> Candidate? {
        guard id.provider == self.id, let slot = names.firstIndex(of: id.key),
              let score = engine.score(query.text, slot: slot) else { return nil }
        return Candidate(item: makeItem(id.key), score: score)
    }
}

/// A provider whose results arrive when the test says so.
@MainActor
final class FakeStreamProvider: Provider {
    let id: ProviderID
    var continuations: [String: AsyncStream<[Candidate]>.Continuation] = [:]
    init(id: ProviderID) { self.id = id }

    func query(_ query: Query, into results: inout [Candidate]) {}

    func queryStream(_ query: Query) -> AsyncStream<[Candidate]>? {
        let (stream, continuation) = AsyncStream<[Candidate]>.makeStream()
        continuations[query.raw] = continuation
        return stream
    }

    func row(_ name: String, score: Int32) -> Candidate {
        Candidate(item: Item(id: ItemID(provider: id, key: name), kind: .file, title: name), score: score)
    }
}

/// The smallest ranker that learns from picks, to prove the hook carries what a
/// real learning module needs: one pick gives a small boost, the same pick
/// twice becomes an override for that exact query.
@MainActor
final class LearningDouble: Ranker {
    var picks: [String: [ItemID: Int]] = [:]
    var events: [PickEvent] = []

    func learnedItemIDs(for query: Query) -> [ItemID] { Array((picks[query.raw] ?? [:]).keys) }

    func rerank(query: Query, candidates: inout [Candidate]) {
        guard let learned = picks[query.raw] else { return }
        for i in candidates.indices {
            guard let n = learned[candidates[i].item.id] else { continue }
            candidates[i].score += 2
            if n >= 2 { candidates[i].pin = PinLevel.learned }
        }
    }

    func recordPick(_ event: PickEvent) {
        events.append(event)
        picks[event.query, default: [:]][event.item.id, default: 0] += 1
    }

    func forget(itemID: ItemID, query: String?) {
        if let query { picks[query]?[itemID] = nil } else { for k in picks.keys { picks[k]?[itemID] = nil } }
    }

    func hasMemory(of itemID: ItemID, query: String) -> Bool { picks[query]?[itemID] != nil }
}

let fixtureApps = ["Safari", "Slack", "WhatsApp", "Messages", "System Settings", "Sequence Diagram", "Mail",
                   "Calendar", "Chess", "Google Chrome", "Visual Studio Code", "Xcode", "Adobe Photoshop 2026",
                   "Terminal", "Notes", "App Store", "Preview", "Passwords", "FaceTime", "TextEdit", "Music"]
