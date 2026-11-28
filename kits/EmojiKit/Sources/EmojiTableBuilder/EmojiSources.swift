import Foundation

/// Read access to the files the builder derives the table from. Injected so
/// tests point the builder at a fake directory (or at nothing at all).
public protocol EmojiSourceReading: Sendable {
    /// The bytes of the file at `relativePath`, or nil if it cannot be read.
    func data(at relativePath: String) -> Data?
}

/// Reads files below one directory. Read-only.
public struct DirectoryEmojiSource: EmojiSourceReading {
    public let root: URL
    public init(root: URL) { self.root = root }

    /// The CoreEmoji resources shipped with macOS.
    public static let system = DirectoryEmojiSource(
        root: URL(fileURLWithPath: "/System/Library/PrivateFrameworks/CoreEmoji.framework/Versions/A/Resources", isDirectory: true))

    public func data(at relativePath: String) -> Data? {
        try? Data(contentsOf: root.appendingPathComponent(relativePath, isDirectory: false))
    }
}

/// A source with no files: forces the pure-Unicode fallback.
public struct EmptyEmojiSource: EmojiSourceReading {
    public init() {}
    public func data(at relativePath: String) -> Data? { nil }
}

/// The resource paths the builder looks for, relative to the source root.
public enum EmojiSourcePath {
    /// Ordered emoji list with Unicode names, popularity ranks and variant links.
    public static let meta = "emojimeta.dat"
    /// Emoji to friendly English name.
    public static let appleNames = "en.lproj/AppleName.strings"
    /// Record index to weighted English search terms.
    public static let keywords = "SearchModel-en/document_index.plist"
}

/// One record of `emojimeta.dat`.
public struct EmojiMetaRecord: Sendable, Equatable {
    /// 1-based position; the key used by the search model.
    public let index: Int
    public let flags: UInt16
    /// Bits 4-6: skin tone (1, 3, 4, 5, 6 for light to dark; 7 for mixed pairs). Low bits: gender.
    public let toneGender: UInt16
    /// For a skin-tone variant, the index of its base record; for a hair-style
    /// emoji ("👩‍🦰"), the index of the plain person; otherwise 0.
    public let baseIndex: Int
    /// Popularity rank, 1 is most used; 0 is unranked.
    public let rank: Int
    public let string: String
    /// Upper-case Unicode-style name; empty for most sequences.
    public let unicodeName: String
}

public enum EmojiMetaError: Error, Equatable {
    case tooShort
    case sizeMismatch(declared: Int, actual: Int)
    case recordsOverrun
    case badStringOffset(record: Int)
    case badUTF8(record: Int)
    case badBaseIndex(record: Int)
}

/// Parser for `emojimeta.dat`. The format is undocumented; this layout was
/// worked out by inspection on macOS 27.2 and every offset is bounds-checked,
/// so a changed format fails with an error instead of producing rubbish.
///
///     header (10 bytes): u16 0, u16 recordCount, u16 (unknown), u32 fileSize
///     record (16 bytes): u16 flags, u16 toneGender, u16 baseIndex, u16 rank,
///                        u32 emojiOffset, u32 nameOffset
///     then NUL-terminated UTF-8 strings; nameOffset == fileSize means "no name".
public enum EmojiMetaParser {
    public static func parse(_ data: Data) throws -> [EmojiMetaRecord] {
        let bytes = [UInt8](data)
        guard bytes.count >= 10 else { throw EmojiMetaError.tooShort }
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        let count = u16(2)
        let declared = u32(6)
        guard declared == bytes.count else { throw EmojiMetaError.sizeMismatch(declared: declared, actual: bytes.count) }
        let stringsStart = 10 + count * 16
        guard stringsStart <= bytes.count else { throw EmojiMetaError.recordsOverrun }

        func cString(at offset: Int, record: Int) throws -> String {
            guard offset >= stringsStart, offset < bytes.count else { throw EmojiMetaError.badStringOffset(record: record) }
            guard let end = bytes[offset...].firstIndex(of: 0) else { throw EmojiMetaError.badStringOffset(record: record) }
            guard let s = String(validating: bytes[offset..<end], as: UTF8.self) else {
                throw EmojiMetaError.badUTF8(record: record)
            }
            return s
        }

        var records: [EmojiMetaRecord] = []
        records.reserveCapacity(count)
        for i in 0..<count {
            let o = 10 + i * 16
            let baseIndex = u16(o + 4)
            guard baseIndex <= count else { throw EmojiMetaError.badBaseIndex(record: i + 1) }
            let string = try cString(at: u32(o + 8), record: i + 1)
            let nameOffset = u32(o + 12)
            let name = nameOffset == bytes.count ? "" : try cString(at: nameOffset, record: i + 1)
            records.append(EmojiMetaRecord(index: i + 1, flags: UInt16(u16(o)), toneGender: UInt16(u16(o + 2)),
                                           baseIndex: baseIndex, rank: u16(o + 6), string: string, unicodeName: name))
        }
        return records
    }
}
