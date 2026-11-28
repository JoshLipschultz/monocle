import Foundation

/// Item ids as dictionary keys, compared and hashed **byte for byte** (UTF-8).
///
/// Swift's own `String` hashing and `==` use canonical equivalence: for text
/// that is not known to be NFC (decomposed file names, which is what APFS and
/// FileManager hand back for accented, Japanese or Korean names) they
/// normalise through temporary buffers, costing about 1.4 us and one heap
/// allocation per id. Byte-wise identity is form-independent in cost and
/// allocation-free for native strings, so `adjust` stays flat whatever the ids
/// contain.
///
/// Consequence: two ids that differ only in Unicode normalisation are two
/// different items. The launcher must pass the same spelling to `recordPick`
/// and `adjust` (both come from the same index, so they do).
struct ItemKey: Hashable {
    let id: String

    init(_ id: String) { self.id = id }

    @inline(__always)
    func hash(into hasher: inout Hasher) {
        let done: Void? = id.utf8.withContiguousStorageIfAvailable { buf in
            hasher.combine(bytes: UnsafeRawBufferPointer(buf))
        }
        if done == nil {
            // Bridged, non-contiguous string: hash byte by byte (no allocation).
            for b in id.utf8 { hasher.combine(b) }
        }
        hasher.combine(id.utf8.count)
    }

    @inline(__always)
    static func == (a: ItemKey, b: ItemKey) -> Bool {
        let au = a.id.utf8, bu = b.id.utf8
        guard au.count == bu.count else { return false }
        let fast: Bool? = au.withContiguousStorageIfAvailable { pa in
            bu.withContiguousStorageIfAvailable { pb in
                pa.count == 0 || memcmp(pa.baseAddress!, pb.baseAddress!, pa.count) == 0
            }
        } ?? nil
        if let fast { return fast }
        return au.elementsEqual(bu)
    }
}
