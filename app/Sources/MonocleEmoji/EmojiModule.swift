import Foundation
import MonocleCore
import EmojiKit

/// Emoji and symbol search: type ":" or "emoji " and a name, get matching emoji and text
/// symbols, Return copies the one shown and remembers it as recently used.
///
/// Registers:
/// - the provider "emoji" (`EmojiProvider`), which answers only under its two keywords
///   (":" exclusive, "emoji " not: its rows are pinned above the others'), from the synchronous `query(_:into:)`, through EmojiKit's own matcher;
/// - the actions for the kind it mints (`EmojiActions`): Copy to Clipboard (the default),
///   Choose Skin Tone… (a nested list), Copy Name, Remove from Recently Used;
/// - a settings page: the default skin tone, and clearing the usage history.
///
/// Nothing is read here: the usage file (`Modules/Emoji/emoji-usage.json` under the storage
/// root) and the bundled index are loaded in the provider's `start(host:)`.
///
/// Kit linked to this target: `EmojiKit`. See ../kits/EmojiKit/README.md.
public enum EmojiModule: MonocleModule {
    public static let moduleName = "Emoji"
    public static let isImplemented = true

    public static func register(in registrar: ModuleRegistrar) {
        let directory = registrar.storage.moduleDirectory(moduleName)
        let clock = EmojiClockAdapter(clock: registrar.clock)
        let store = EmojiStore { EmojiSearcher(storage: FileEmojiStorage(directory: directory), clock: clock) }
        registrar.add(provider: EmojiProvider(store: store))
        registrar.add(actions: EmojiActions(store: store), for: [EmojiProvider.kind])
        registrar.add(settingsPane: EmojiSettings.pane(store: store))
    }
}

/// Monocle's clock as the kit's clock, so usage fades by the injected time.
struct EmojiClockAdapter: EmojiClock {
    let clock: any MonocleClock
    func now() -> Date { clock.now() }
}

/// The one `EmojiSearcher` shared by the provider, the actions and the settings page.
/// Empty until the provider starts, so `register(in:)` touches neither the disk nor the index.
@MainActor
final class EmojiStore {
    private let make: @Sendable () -> EmojiSearcher
    private(set) var searcher: EmojiSearcher?
    /// Set by the provider: tells the app that the rows of a blank query (recents) or the
    /// tone of the rows changed.
    var onChange: (() -> Void)?

    init(make: @escaping @Sendable () -> EmojiSearcher) { self.make = make }

    /// Reads the usage file and builds the bundled index (about 8 ms the first time in a
    /// release build, then under 1 ms). Called from `start(host:)` and `reindex()`.
    func load() { searcher = make() }

    func changed() { onChange?() }
}
