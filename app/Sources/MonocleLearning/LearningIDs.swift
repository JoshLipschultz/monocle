import Foundation
import MonocleCore

/// The two strings of a `MonocleCore.ItemID`, hashed and compared byte for byte (UTF-8).
///
/// Swift's own `String` hashing goes through canonical equivalence, which costs a temporary
/// buffer for names that are not known to be NFC (decomposed file names, which is what the file
/// system returns for accented names). `rerank` looks every candidate up once per keystroke, so
/// this key keeps that lookup flat and free of allocation whatever the names contain, the same
/// choice LearningKit makes for its own ids.
struct ItemRef: Hashable {
    let provider: String
    let key: String

    @inline(__always)
    init(provider: String, key: String) {
        self.provider = provider
        self.key = key
    }

    @inline(__always)
    init(_ id: ItemID) {
        self.provider = id.provider.rawValue
        self.key = id.key
    }

    @inline(__always)
    private static func combine(_ s: String, into hasher: inout Hasher) {
        let done: Void? = s.utf8.withContiguousStorageIfAvailable { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        if done == nil { for b in s.utf8 { hasher.combine(b) } }
        hasher.combine(s.utf8.count)
    }

    @inline(__always)
    private static func same(_ a: String, _ b: String) -> Bool {
        let au = a.utf8, bu = b.utf8
        guard au.count == bu.count else { return false }
        let fast: Bool? = au.withContiguousStorageIfAvailable { pa in
            bu.withContiguousStorageIfAvailable { pb in
                pa.count == 0 || memcmp(pa.baseAddress!, pb.baseAddress!, pa.count) == 0
            }
        } ?? nil
        return fast ?? au.elementsEqual(bu)
    }

    @inline(__always)
    func hash(into hasher: inout Hasher) {
        ItemRef.combine(key, into: &hasher)
        ItemRef.combine(provider, into: &hasher)
    }

    @inline(__always)
    static func == (a: ItemRef, b: ItemRef) -> Bool { same(a.key, b.key) && same(a.provider, b.provider) }
}

/// How a `MonocleCore.ItemID` is written as the one stable string LearningKit stores:
/// the provider id, U+001F (unit separator), the key. The provider is part of it because two
/// providers may use the same key for different rows (an application and the same application
/// as a running app). The key is passed through unchanged, in the spelling the provider's index
/// holds, as the kit asks.
enum StoredID {
    static let separator: Character = "\u{1F}"

    static func encode(_ id: ItemID) -> String {
        var s = String()
        s.reserveCapacity(id.provider.rawValue.utf8.count + 1 + id.key.utf8.count)
        s.append(id.provider.rawValue)
        s.append(separator)
        s.append(id.key)
        s.makeContiguousUTF8()
        return s
    }

    /// nil for a string this module did not write (no separator, or an empty half).
    static func decode(_ stored: String) -> ItemID? {
        guard let i = stored.firstIndex(of: separator) else { return nil }
        let provider = String(stored[..<i])
        let key = String(stored[stored.index(after: i)...])
        guard !provider.isEmpty, !key.isEmpty else { return nil }
        return ItemID(provider: ProviderID(provider), key: key)
    }
}
