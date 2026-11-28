import Foundation

/// What is known about a copied image.
public struct ClipboardImageInfo: Sendable, Equatable, Codable {
    /// Pasteboard type the bytes came in as, e.g. "public.png".
    public var type: String
    /// Size of the image data in bytes.
    public var byteCount: Int
    /// Pixel size read from the file header; nil when the header could not be parsed.
    public var pixelWidth: Int?
    public var pixelHeight: Int?

    public init(type: String, byteCount: Int, pixelWidth: Int? = nil, pixelHeight: Int? = nil) {
        self.type = type
        self.byteCount = byteCount
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// Short format name for display ("PNG", "TIFF", ...).
    public var formatName: String {
        switch type {
        case PasteboardType.png: return "PNG"
        case PasteboardType.tiff: return "TIFF"
        case PasteboardType.jpeg: return "JPEG"
        case PasteboardType.gif: return "GIF"
        case PasteboardType.heic: return "HEIC"
        default: return "Image"
        }
    }
}

/// Reads pixel dimensions from PNG, GIF, JPEG and TIFF headers without ImageIO.
/// Every read is bounds-checked; malformed or truncated data yields nil.
enum ImageProbe {
    static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        data.withUnsafeBytes { raw -> (Int, Int)? in
            let r = Reader(bytes: raw)
            return png(r) ?? gif(r) ?? jpeg(r) ?? tiff(r)
        }.flatMap { $0.0 > 0 && $0.1 > 0 ? (width: $0.0, height: $0.1) : nil }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var count: Int { bytes.count }
        func u8(_ i: Int) -> Int? {
            i >= 0 && i < bytes.count ? Int(bytes[i]) : nil
        }
        func u16(_ i: Int, little: Bool) -> Int? {
            guard let a = u8(i), let b = u8(i &+ 1) else { return nil }
            return little ? (b << 8 | a) : (a << 8 | b)
        }
        func u32(_ i: Int, little: Bool) -> Int? {
            guard let a = u16(i, little: little), let b = u16(i &+ 2, little: little) else { return nil }
            return little ? (b << 16 | a) : (a << 16 | b)
        }
        func starts(with sig: [UInt8]) -> Bool {
            guard bytes.count >= sig.count else { return false }
            for (i, s) in sig.enumerated() where bytes[i] != s { return false }
            return true
        }
    }

    private static func png(_ r: Reader) -> (Int, Int)? {
        // Signature, then the IHDR chunk (length 13) which must come first.
        guard r.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]),
              let w = r.u32(16, little: false), let h = r.u32(20, little: false) else { return nil }
        return (w, h)
    }

    private static func gif(_ r: Reader) -> (Int, Int)? {
        guard r.starts(with: [0x47, 0x49, 0x46, 0x38]),
              let w = r.u16(6, little: true), let h = r.u16(8, little: true) else { return nil }
        return (w, h)
    }

    private static func jpeg(_ r: Reader) -> (Int, Int)? {
        guard r.starts(with: [0xFF, 0xD8]) else { return nil }
        var i = 2
        var steps = 0
        while steps < 4096 {
            steps += 1
            guard let ff = r.u8(i), ff == 0xFF, let marker = r.u8(i + 1) else { return nil }
            if marker == 0xFF { i += 1; continue }              // fill byte
            if marker == 0xD8 || (0xD0...0xD7).contains(marker) || marker == 0x01 {
                i += 2; continue                                  // no payload
            }
            if marker == 0xD9 || marker == 0xDA { return nil }   // end / scan data before any SOF
            guard let length = r.u16(i + 2, little: false), length >= 2 else { return nil }
            let isSOF = (0xC0...0xCF).contains(marker) && marker != 0xC4 && marker != 0xC8 && marker != 0xCC
            if isSOF {
                guard let h = r.u16(i + 5, little: false), let w = r.u16(i + 7, little: false) else { return nil }
                return (w, h)
            }
            i += 2 + length
        }
        return nil
    }

    private static func tiff(_ r: Reader) -> (Int, Int)? {
        let little: Bool
        if r.starts(with: [0x49, 0x49, 0x2A, 0x00]) { little = true }
        else if r.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { little = false }
        else { return nil }
        guard let ifd = r.u32(4, little: little), ifd >= 8, ifd < r.count,
              let entries = r.u16(ifd, little: little) else { return nil }
        var width: Int?
        var height: Int?
        for n in 0..<min(entries, 512) {
            let e = ifd + 2 + n * 12
            guard let tag = r.u16(e, little: little), let type = r.u16(e + 2, little: little) else { return nil }
            guard tag == 256 || tag == 257 else { continue }
            let value: Int?
            switch type {
            case 3: value = r.u16(e + 8, little: little)   // SHORT
            case 4: value = r.u32(e + 8, little: little)   // LONG
            default: value = nil
            }
            if tag == 256 { width = value } else { height = value }
        }
        guard let w = width, let h = height else { return nil }
        return (w, h)
    }
}
