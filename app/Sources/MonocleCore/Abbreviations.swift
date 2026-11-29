import Foundation

/// One hand-assigned abbreviation (SPEC 24): typing exactly `text` puts the item first. The
/// title, kind and icon are a snapshot from when it was assigned, for the Keywords page; the
/// item itself is found again by its id.
public struct Abbreviation: Codable, Equatable, Sendable, Identifiable {
    /// As the user typed it (case kept for showing); matched folded (`AbbreviationStore.fold`).
    public var text: String
    public var itemID: ItemID
    public var title: String
    public var kind: ItemKind
    public var icon: ItemIcon

    public var id: String { itemID.description }

    public init(text: String, itemID: ItemID, title: String, kind: ItemKind, icon: ItemIcon = .none) {
        self.text = text
        self.itemID = itemID
        self.title = title
        self.kind = kind
        self.icon = icon
    }
}

/// The abbreviations the user assigned by hand ("ff" for a folder, "tax" for a spreadsheet),
/// at most one per item, kept in `<storage>/abbreviations.json` on this Mac only. Hand-made, so
/// Forget Everything on the Learning page leaves them alone. Change them through
/// `KeywordCatalog`, which checks them against the keywords and each other.
///
/// The keystroke reads it once (`itemID(forQuery:)`): a dictionary lookup on the folded text,
/// and nothing at all while there are none or the text is longer than any could be.
@MainActor
public final class AbbreviationStore {
    public static let maximumLength = 12

    private let file: URL?
    public private(set) var entries: [Abbreviation] = []
    private var byText: [String: Int] = [:]
    private var byItem: [ItemID: Int] = [:]
    /// Called after every change. One observer: the Keywords page sets it while it is open.
    public var onChange: (@MainActor () -> Void)?

    /// Reads `file` (nil: memory only, for tests). A missing or unreadable file is an empty store.
    public init(file: URL?) {
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let stored = try? JSONDecoder().decode([Abbreviation].self, from: data) {
            entries = stored
        }
        reindex()
    }

    /// Where the app keeps them.
    public static func file(in storage: StorageRoot) -> URL { storage.url.appendingPathComponent("abbreviations.json") }

    /// The form abbreviations are compared in, the matcher's (`MatchEngine.searchKey`): trimmed,
    /// accents of Latin, Greek and Cyrillic letters removed, lowercased. "FF" is "ff", "été" is "ete".
    public static func fold(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.utf8.allSatisfy({ $0 < 0x80 }) { return trimmed.lowercased() }
        return MatchEngine.searchKey(trimmed).lowercased()
    }

    /// The item whose abbreviation the typed text is exactly, or nil. The keystroke path: nothing
    /// is folded while there are no abbreviations or the text is too long to be one, and text
    /// already in folded form (lower-case ASCII, no spaces) is looked up as it is.
    public func itemID(forQuery raw: String) -> ItemID? {
        guard !byText.isEmpty, !raw.isEmpty, raw.utf8.count <= 4 * AbbreviationStore.maximumLength else { return nil }
        if let i = byText[raw] { return entries[i].itemID }
        guard raw.utf8.contains(where: { ($0 >= 0x41 && $0 <= 0x5A) || $0 >= 0x80 || $0 == 0x20 || $0 == 0x09 }) else { return nil }
        return byText[AbbreviationStore.fold(raw)].map { entries[$0].itemID }
    }

    public func abbreviation(for itemID: ItemID) -> Abbreviation? { byItem[itemID].map { entries[$0] } }

    /// The abbreviation `text` stands for now, whichever item has it.
    public func abbreviation(text: String) -> Abbreviation? { byText[AbbreviationStore.fold(text)].map { entries[$0] } }

    /// Gives `item` the abbreviation `text`, in place of any it had. The caller has checked it
    /// (`KeywordCatalog.validateAbbreviation`).
    public func set(_ text: String, for item: Item) {
        let shown = text.trimmingCharacters(in: .whitespacesAndNewlines)
        entries.removeAll { $0.itemID == item.id }
        entries.append(Abbreviation(text: shown, itemID: item.id, title: item.title, kind: item.kind, icon: item.icon))
        changed()
    }

    /// Changes the text of an existing abbreviation, keeping its item's snapshot.
    public func rename(_ itemID: ItemID, to text: String) {
        guard let i = byItem[itemID] else { return }
        entries[i].text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        changed()
    }

    public func remove(_ itemID: ItemID) {
        guard byItem[itemID] != nil else { return }
        entries.removeAll { $0.itemID == itemID }
        changed()
    }

    private func reindex() {
        entries.sort { $0.text.localizedStandardCompare($1.text) == .orderedAscending }
        byText.removeAll(keepingCapacity: true)
        byItem.removeAll(keepingCapacity: true)
        for (i, e) in entries.enumerated() {
            byText[AbbreviationStore.fold(e.text)] = i
            byItem[e.itemID] = i
        }
    }

    private func changed() {
        reindex()
        save()
        onChange?()
    }

    private func save() {
        guard let file else { return }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            if entries.isEmpty, !FileManager.default.fileExists(atPath: file.path) { return }
            try encoder.encode(entries).write(to: file, options: .atomic)
        } catch {
            Log.line("abbreviations: could not save: \(error.localizedDescription)")
        }
    }
}
