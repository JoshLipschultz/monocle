import Foundation

/// Capture, retention and display settings. All values are plain data; change
/// them at any time with `ClipboardHistory.updateConfiguration`.
public struct ClipboardConfiguration: Sendable, Equatable {
    /// Bundle ids whose copies are never recorded (compared case-insensitively).
    public var excludedBundleIDs: Set<String>
    /// Extra pasteboard types that make an item be skipped, on top of the
    /// nspasteboard.org markers and `PasteboardType.knownPasswordManagerTypes`.
    public var additionalSkippedTypes: Set<String>

    /// Plain text larger than this many UTF-8 bytes is skipped entirely.
    public var maxTextBytes: Int
    /// RTF or HTML larger than this is dropped; the plain text is still kept.
    public var maxRichTextBytes: Int
    /// Keep RTF/HTML alongside the plain text.
    public var captureRichText: Bool
    /// Record file copies (as paths only; file contents are never read).
    public var captureFiles: Bool
    /// A file copy whose paths total more than this many UTF-8 bytes is
    /// skipped entirely (never shortened: restoring must put back the same
    /// selection). The whole list is kept in memory and in the index, so
    /// this bounds what one "select all, copy" can add to both.
    public var maxFileListBytes: Int
    /// Record image copies at all.
    public var captureImages: Bool
    /// Store the image bytes so the image can be restored. When false only
    /// metadata (format, byte count, pixel size) is kept.
    public var storeImageBlobs: Bool
    /// Images larger than this keep metadata only (no blob).
    public var maxImageBlobBytes: Int
    /// Images larger than this are skipped entirely.
    public var maxImageBytes: Int

    /// Maximum number of unpinned items. Pinned items never count and are never evicted.
    public var maxItems: Int
    /// Unpinned items older than this (since last copied) are removed. nil keeps them forever.
    public var maxAge: TimeInterval?

    /// Maximum title length in characters (grapheme clusters), including the ellipsis.
    public var titleLength: Int
    /// UTF-8 bytes of plain text (or of the joined file paths) kept as
    /// `searchText` in memory and in the index. Longer text lives in a blob
    /// and is searchable by this prefix only.
    public var inlineTextBytes: Int

    public init(
        excludedBundleIDs: Set<String> = ClipboardConfiguration.defaultExcludedBundleIDs,
        additionalSkippedTypes: Set<String> = [],
        maxTextBytes: Int = 1_000_000,
        maxRichTextBytes: Int = 2_000_000,
        captureRichText: Bool = true,
        captureFiles: Bool = true,
        maxFileListBytes: Int = 65_536,
        captureImages: Bool = true,
        storeImageBlobs: Bool = true,
        maxImageBlobBytes: Int = 8_000_000,
        maxImageBytes: Int = 64_000_000,
        maxItems: Int = 200,
        maxAge: TimeInterval? = 30 * 24 * 3600,
        titleLength: Int = 100,
        inlineTextBytes: Int = 4096
    ) {
        self.excludedBundleIDs = excludedBundleIDs
        self.additionalSkippedTypes = additionalSkippedTypes
        self.maxTextBytes = maxTextBytes
        self.maxRichTextBytes = maxRichTextBytes
        self.captureRichText = captureRichText
        self.captureFiles = captureFiles
        self.maxFileListBytes = maxFileListBytes
        self.captureImages = captureImages
        self.storeImageBlobs = storeImageBlobs
        self.maxImageBlobBytes = maxImageBlobBytes
        self.maxImageBytes = maxImageBytes
        self.maxItems = maxItems
        self.maxAge = maxAge
        self.titleLength = titleLength
        self.inlineTextBytes = inlineTextBytes
    }

    /// Password managers excluded by default. Bundle ids are from memory and
    /// not re-verified against installed apps (see README); the host should
    /// let the user edit the list.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.apple.Passwords",
        "com.apple.keychainaccess",
        "com.bitwarden.desktop",
        "org.keepassxc.keepassxc",
        "com.lastpass.LastPass",
        "com.dashlane.dashlanephonefinal",
        "in.sinew.Enpass-Desktop",
    ]
}
