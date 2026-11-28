import Foundation
import os

/// The user's choices, passed on every call so a change in Settings applies at once.
public struct SelectionSettings: Sendable, Hashable {
    /// Read selected text from apps other than Finder through Accessibility. Off by
    /// default (§20: opt-in).
    public var textFromOtherAppsEnabled: Bool

    public init(textFromOtherAppsEnabled: Bool = false) {
        self.textFromOtherAppsEnabled = textFromOtherAppsEnabled
    }
}

/// Fixed when the coordinator is created.
public struct SelectionConfiguration: Sendable, Hashable {
    public static let finderBundleID = "com.apple.finder"
    /// Password managers and the like: never read, even with text reading on.
    public static let defaultExcludedBundleIDs: Set<String> = [
        "com.apple.keychainaccess",
        "com.apple.Passwords",
        "com.1password.1password",
        "com.agilebits.onepassword7",
        "com.bitwarden.desktop",
        "in.sinew.Enpass-Desktop",
        "com.lastpass.LastPass",
        "org.keepassxc.keepassxc",
    ]

    /// Upper bound for `maximumTextLength` and `maximumFileCount`. Leaves readers room
    /// to ask for "one more than the cap" without overflow.
    public static let limitCeiling = 1_000_000
    public static let deadlineRange: ClosedRange<TimeInterval> = 0.001...10
    public static let systemCallTimeoutCeiling: TimeInterval = 30
    public static let tokenLifetimeRange: ClosedRange<TimeInterval> = 0.05...60

    // Every field is clamped when it is set (in init and on every later assignment), and
    // the coordinator clamps once more when it is created, so no value can reach a reader
    // out of range: NaN, negative, zero or `Int.max` all become something sane.

    /// How long the coordinator waits for a reader before returning `.none`. Default
    /// 250 ms, clamped to 1 ms...10 s; NaN or <= 0 gives the default.
    public var deadline: TimeInterval {
        get { _deadline }
        set { _deadline = Self.cleanDeadline(newValue) }
    }
    /// The timeout readers give their own system call (Apple Event, AX messaging). A
    /// little longer than `deadline`, so Finder is not interrupted mid-reply; the late
    /// answer is discarded. Never shorter than `deadline`, at most 30 s.
    public var systemCallTimeout: TimeInterval {
        get { max(_systemCallTimeout, _deadline) }
        set { _systemCallTimeout = Self.cleanSystemCallTimeout(newValue) }
    }
    /// Selected text is cut to this many characters (grapheme clusters). Default 2,000,
    /// clamped to 1...1,000,000.
    public var maximumTextLength: Int {
        get { _maximumTextLength }
        set { _maximumTextLength = Self.cleanLimit(newValue) }
    }
    /// At most this many files are kept. Default 1,000, clamped to 1...1,000,000.
    public var maximumFileCount: Int {
        get { _maximumFileCount }
        set { _maximumFileCount = Self.cleanLimit(newValue) }
    }
    /// A hold token older than this is refused. Default 5 s, clamped to 0.05...60 s; NaN
    /// or <= 0 gives the default.
    public var tokenLifetime: TimeInterval {
        get { _tokenLifetime }
        set { _tokenLifetime = Self.cleanTokenLifetime(newValue) }
    }
    /// The launcher's own bundle id: holding with the launcher frontmost reads nothing.
    public var launcherBundleID: String?
    public var finderBundleID: String
    public var excludedBundleIDs: Set<String>

    private var _deadline: TimeInterval
    private var _systemCallTimeout: TimeInterval
    private var _maximumTextLength: Int
    private var _maximumFileCount: Int
    private var _tokenLifetime: TimeInterval

    public init(
        deadline: TimeInterval = 0.25,
        systemCallTimeout: TimeInterval = 1.0,
        maximumTextLength: Int = 2_000,
        maximumFileCount: Int = 1_000,
        tokenLifetime: TimeInterval = 5.0,
        launcherBundleID: String? = nil,
        finderBundleID: String = SelectionConfiguration.finderBundleID,
        excludedBundleIDs: Set<String> = SelectionConfiguration.defaultExcludedBundleIDs
    ) {
        _deadline = Self.cleanDeadline(deadline)
        _systemCallTimeout = Self.cleanSystemCallTimeout(systemCallTimeout)
        _maximumTextLength = Self.cleanLimit(maximumTextLength)
        _maximumFileCount = Self.cleanLimit(maximumFileCount)
        _tokenLifetime = Self.cleanTokenLifetime(tokenLifetime)
        self.launcherBundleID = launcherBundleID
        self.finderBundleID = finderBundleID
        self.excludedBundleIDs = excludedBundleIDs
    }

    /// The same configuration with every limit re-clamped (defence in depth).
    var sanitized: SelectionConfiguration {
        var c = self
        c.deadline = _deadline
        c.systemCallTimeout = _systemCallTimeout
        c.maximumTextLength = _maximumTextLength
        c.maximumFileCount = _maximumFileCount
        c.tokenLifetime = _tokenLifetime
        return c
    }

    private static func clean(_ v: TimeInterval, _ fallback: TimeInterval, _ range: ClosedRange<TimeInterval>) -> TimeInterval {
        let x = v.isNaN || v <= 0 ? fallback : v
        return min(max(x, range.lowerBound), range.upperBound)
    }
    static func cleanDeadline(_ v: TimeInterval) -> TimeInterval { clean(v, 0.25, deadlineRange) }
    static func cleanSystemCallTimeout(_ v: TimeInterval) -> TimeInterval { clean(v, 1.0, 0.001...systemCallTimeoutCeiling) }
    static func cleanTokenLifetime(_ v: TimeInterval) -> TimeInterval { clean(v, 5.0, tokenLifetimeRange) }
    static func cleanLimit(_ v: Int) -> Int { min(max(1, v), limitCeiling) }
}

/// Why nothing was read without asking a reader.
public enum SelectionSkipReason: Sendable, Hashable {
    case noFrontmostApp
    case launcherIsFrontmost
    case excludedApp
    case textReadingDisabled
}

/// Which reader to use for an app.
public enum SelectionStrategy: Sendable, Hashable {
    case finder
    case accessibilityText
    case skip(SelectionSkipReason)

    /// Pure: Finder -> Finder reader; any other app -> Accessibility text only when the
    /// user enabled it; else skip. Bundle ids compare case-insensitively.
    public static func choose(for app: SourceApp?, settings: SelectionSettings, configuration: SelectionConfiguration) -> SelectionStrategy {
        guard let app else { return .skip(.noFrontmostApp) }
        if let launcher = configuration.launcherBundleID, app.hasBundleID(launcher) {
            return .skip(.launcherIsFrontmost)
        }
        if app.hasBundleID(configuration.finderBundleID) { return .finder }
        if configuration.excludedBundleIDs.contains(where: { app.hasBundleID($0) }) {
            return .skip(.excludedApp)
        }
        return settings.textFromOtherAppsEnabled ? .accessibilityText : .skip(.textReadingDisabled)
    }
}

/// How a read went. The item is `.none` for every status except `.read`.
public enum SelectionStatus: Sendable, Hashable {
    case read
    case nothingSelected
    case skipped(SelectionSkipReason)
    case permissionNeeded(SelectionPermission, PermissionStatus)
    /// The reader missed the deadline; its late answer will be discarded.
    case timedOut
    /// The calling task was cancelled (panel dismissed).
    case cancelled
    case failed(SelectionReadError)
    /// The token was used already (by any coordinator), was revoked (its hold was reset,
    /// lost or retracted), belongs to an older hold than one this coordinator used, or is
    /// too old.
    case tokenRejected
}

/// The coordinator's answer. Not stored anywhere by the kit.
public struct SelectionOutcome: Sendable, Hashable {
    public var item: SelectedItem
    public var source: SourceApp?
    public var status: SelectionStatus
    /// True when text was cut to `maximumTextLength` or files to `maximumFileCount`.
    public var wasTruncated: Bool

    public init(item: SelectedItem, source: SourceApp?, status: SelectionStatus, wasTruncated: Bool = false) {
        self.item = item
        self.source = source
        self.status = status
        self.wasTruncated = wasTruncated
    }

    public var displayTitle: String { item.displayTitle() }
    public var symbolName: String { item.symbolName }
}

/// Picks a reader for the frontmost app and reads, under a deadline.
///
/// Privacy rules, enforced here:
/// - Nothing is read without a ``HoldToken``, which only ``HoldDetector`` can mint. Each
///   token works once, across all coordinators; a revoked token (hold reset, lost or
///   retracted), a token from an older hold than one this coordinator used, or one older
///   than `tokenLifetime`, is refused. If the token is revoked while the reader runs, the
///   answer is dropped (`.cancelled`).
/// - Nothing is cached: the coordinator stores no selection, and every call asks the
///   reader again. A reader's late answer (after the deadline) is dropped.
/// - Text is cut to `maximumTextLength` characters.
///
/// Never call this on the keystroke path: the host shows the panel first, then awaits
/// this in a task. It returns within about `deadline`, whatever the reader does.
public final class SelectionCoordinator: Sendable {
    public let configuration: SelectionConfiguration
    private let finderReader: any SelectionSource
    private let textReader: any SelectionSource
    private let clock: any HoldClock
    private let sleeper: SelectionSleeper
    /// The highest token id consumed so far. Holds no selection data.
    private let lastConsumedToken = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    public init(
        finderReader: any SelectionSource,
        textReader: any SelectionSource,
        configuration: SelectionConfiguration = SelectionConfiguration(),
        clock: any HoldClock = SystemUptimeClock(),
        sleeper: @escaping SelectionSleeper = taskSleeper
    ) {
        self.finderReader = finderReader
        self.textReader = textReader
        self.configuration = configuration.sanitized
        self.clock = clock
        self.sleeper = sleeper
    }

    /// Read the selection of `frontmost` (captured when the hold was recognised).
    public func readSelection(for hold: HoldToken, frontmost: SourceApp?, settings: SelectionSettings) async -> SelectionOutcome {
        guard consume(hold) else {
            return SelectionOutcome(item: .none, source: frontmost, status: .tokenRejected)
        }
        if Task.isCancelled {
            return SelectionOutcome(item: .none, source: frontmost, status: .cancelled)
        }

        let strategy = SelectionStrategy.choose(for: frontmost, settings: settings, configuration: configuration)
        let reader: any SelectionSource
        let permission: SelectionPermission
        switch strategy {
        case .skip(let reason):
            return SelectionOutcome(item: .none, source: frontmost, status: .skipped(reason))
        case .finder:
            reader = finderReader
            permission = .finderAutomation
        case .accessibilityText:
            reader = textReader
            permission = .accessibility
        }
        guard let app = frontmost else {
            return SelectionOutcome(item: .none, source: nil, status: .skipped(.noFrontmostApp))
        }

        let request = SelectionRequest(
            app: app,
            deadline: configuration.deadline,
            systemCallTimeout: configuration.systemCallTimeout,
            maximumTextLength: configuration.maximumTextLength,
            maximumFileCount: configuration.maximumFileCount)

        let raced = await runWithDeadline(configuration.deadline, sleeper: sleeper) {
            await reader.readSelection(request)
        }
        // Whatever happened, nobody waits for this request any more: queued reader work
        // that has not started yet must not reach the target app.
        request.abandon()
        switch raced {
        case .timedOut:
            return SelectionOutcome(item: .none, source: app, status: .timedOut)
        case .cancelled:
            return SelectionOutcome(item: .none, source: app, status: .cancelled)
        case .value(let result):
            if Task.isCancelled || hold.isRevoked {
                // The panel was dismissed, or the hold was reset or retracted while the
                // reader ran: drop the answer.
                return SelectionOutcome(item: .none, source: app, status: .cancelled)
            }
            return outcome(for: result, app: app, permission: permission, strategy: strategy)
        }
    }

    // MARK: - Private

    private func consume(_ token: HoldToken) -> Bool {
        let age = clock.now - token.recognisedAt
        guard age.isFinite, age >= -HoldConfiguration.maximumTimestampSkew, age <= configuration.tokenLifetime else {
            return false
        }
        return lastConsumedToken.withLock { last in
            guard token.id > last else { return false }
            // Global single use and revocation live in the token's shared state.
            guard token.consumeIfLive() else { return false }
            last = token.id
            return true
        }
    }

    private func outcome(for result: SelectionReadResult, app: SourceApp, permission: SelectionPermission, strategy: SelectionStrategy) -> SelectionOutcome {
        switch result {
        case .nothingSelected:
            return SelectionOutcome(item: .none, source: app, status: .nothingSelected)
        case .permissionNeeded(let status):
            return SelectionOutcome(item: .none, source: app, status: .permissionNeeded(permission, status))
        case .failed(let error):
            return SelectionOutcome(item: .none, source: app, status: .failed(error))
        case .files(let urls):
            // A text reader returning files (or the reverse) is a reader bug; accept what
            // it says, the item type is self-describing.
            let normalized = SelectedItem.files(urls).normalized
            guard case .files(let kept) = normalized else {
                return SelectionOutcome(item: .none, source: app, status: .nothingSelected)
            }
            let truncated = kept.count > configuration.maximumFileCount
            let item = SelectedItem.files(Array(kept.prefix(configuration.maximumFileCount)))
            return SelectionOutcome(item: item, source: app, status: .read, wasTruncated: truncated)
        case .text(let text):
            let limit = configuration.maximumTextLength
            // Fits as is: keep it exactly (walks at most `limit` characters).
            if text.index(text.startIndex, offsetBy: limit, limitedBy: text.endIndex).map({ $0 == text.endIndex }) ?? true {
                guard SelectedItem.text(text).normalized != .none else {
                    return SelectionOutcome(item: .none, source: app, status: .nothingSelected)
                }
                return SelectionOutcome(item: .text(text), source: app, status: .read)
            }
            // Too long: drop leading whitespace first, so the cut can never keep only
            // blanks, then cut. The first kept character is non-blank, so the item is too.
            guard let start = text.firstIndex(where: { !SelectedItem.isBlank($0) }) else {
                return SelectionOutcome(item: .none, source: app, status: .nothingSelected)
            }
            let body = text[start...]
            let cut = body.index(body.startIndex, offsetBy: limit, limitedBy: body.endIndex) ?? body.endIndex
            let truncated = cut < body.endIndex
            return SelectionOutcome(item: .text(String(body[..<cut])), source: app, status: .read, wasTruncated: truncated)
        }
    }
}
