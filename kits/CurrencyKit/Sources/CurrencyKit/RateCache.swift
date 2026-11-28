import Foundation

/// Where the cache bytes live. Injected so tests use a temporary directory
/// or an in-memory fake; never called on the keystroke path.
public protocol RateStorage: Sendable {
    /// The stored bytes, or nil when nothing readable is there.
    func read() -> Data?
    /// Replaces the stored bytes atomically: a reader sees either the old
    /// file or the new one, never a partial write.
    func write(_ data: Data) throws
}

/// The real storage: one file in a directory you choose (for the app,
/// something like `Application Support/Monocle/Currency/`). The directory is
/// created on first write. Writes go to a temporary file that is then renamed
/// over the target (`Data.WritingOptions.atomic`).
public struct FileRateStorage: RateStorage {
    public let fileURL: URL

    /// The schema version is part of the default file name, so a future
    /// format never overwrites a file an older build can still read.
    public init(directory: URL, fileName: String = "rates-v\(RateCache.schemaVersion).json") {
        self.fileURL = directory.appendingPathComponent(fileName, isDirectory: false)
    }

    public func read() -> Data? {
        // Size is checked before reading so a huge or special file is never
        // pulled into memory.
        guard let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              values.isRegularFile == true, let size = values.fileSize,
              size > 0, size <= RateCache.maxBytes else { return nil }
        return try? Data(contentsOf: fileURL)
    }

    public func write(_ data: Data) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}

/// The on-disk cache format.
///
/// ```json
/// {"schema":1,"base":"EUR","date":"2026-11-27","fetchedOn":"2026-11-28",
///  "rates":{"JPY":"163.42","USD":"1.08"}}
/// ```
/// Rates are strings holding exact decimal text. `fetchedOn` is the UTC day
/// of the last successful refresh and is what limits refreshing to once a
/// day; it is absent when the table did not come from the network.
public enum RateCache {
    /// Bump when the format changes incompatibly. A file with any other
    /// schema number is treated as "no cache": it is neither used nor
    /// deleted.
    public static let schemaVersion = 1
    static let maxBytes = 1 << 20

    public struct Contents: Sendable, Equatable {
        public let table: RateTable
        public let fetchedOn: RateDate?

        public init(table: RateTable, fetchedOn: RateDate?) {
            self.table = table
            self.fetchedOn = fetchedOn
        }
    }

    /// Deterministic output: keys in a fixed order, codes sorted.
    public static func encode(_ contents: Contents) -> Data {
        var out = "{\"schema\":\(schemaVersion),\"base\":\"\(contents.table.base)\",\"date\":\"\(contents.table.date)\""
        if let fetchedOn = contents.fetchedOn { out += ",\"fetchedOn\":\"\(fetchedOn)\"" }
        out += ",\"rates\":{"
        var first = true
        for code in contents.table.rates.keys.sorted() where code != contents.table.base {
            guard let rate = contents.table.rates[code] else { continue }
            out += first ? "" : ","
            first = false
            // Codes are three ASCII letters and the rate text is digits and
            // a point, so neither needs JSON escaping.
            out += "\"\(code)\":\"\(rate)\""
        }
        out += "}}\n"
        return Data(out.utf8)
    }

    /// Nil for anything that is not a complete, valid cache of this schema:
    /// wrong or missing schema number, bad JSON, duplicate keys, bad base or
    /// date, any rate entry that is not exact decimal text, or no rates. An
    /// unreadable `fetchedOn` alone does not spoil the rates; it reads as nil.
    public static func decode(_ data: Data) -> Contents? {
        guard data.count <= maxBytes, let members = MiniJSON.parse(data)?.members else { return nil }
        var fields: [String: MiniJSON.Value] = [:]
        for member in members {
            let key = member.key, value = member.value
            guard fields.updateValue(value, forKey: key) == nil else { return nil }
        }
        guard case let .number(schema)? = fields["schema"], schema == String(schemaVersion),
              case let .string(base)? = fields["base"],
              case let .string(dateText)? = fields["date"], let date = RateDate(dateText),
              let rateMembers = fields["rates"]?.members else { return nil }
        var rates: [String: Decimal] = [:]
        rates.reserveCapacity(rateMembers.count)
        for member in rateMembers {
            let code = member.key, value = member.value
            // The kit wrote this file itself, so anything unexpected means
            // corruption: reject the file rather than use part of it.
            guard CurrencyCode.normalise(code) == code, rates[code] == nil,
                  case let .string(text) = value, let rate = StrictDecimal.parse(text),
                  RateTable.isUsable(rate) else { return nil }
            rates[code] = rate
        }
        guard CurrencyCode.normalise(base) == base, let table = RateTable(base: base, date: date, rates: rates) else {
            return nil
        }
        var fetchedOn: RateDate?
        if case let .string(text)? = fields["fetchedOn"] { fetchedOn = RateDate(text) }
        return Contents(table: table, fetchedOn: fetchedOn)
    }
}
