import Foundation
import MonocleCore
import EmojiKit

/// The actions of an emoji row. Every side effect goes through `ActionContext.host`.
///
/// - **Copy to Clipboard** (default, Return): copies the string shown, records the use.
/// - **Choose Skin Tone…** (only for emoji that have tones): a further list of the six
///   forms; picking one copies it and the kit remembers that tone for this emoji.
/// - **Copy Name**: the emoji's name as text.
/// - **Remove from Recently Used** (only when it is there): forgets the use, stays open.
@MainActor
final class EmojiActions: ActionProvider {
    static let copyID: ActionID = "emoji.copy"
    static let skinToneID: ActionID = "emoji.skinTone"
    static let copyNameID: ActionID = "emoji.copyName"
    static let forgetUseID: ActionID = "emoji.forgetUse"

    private let store: EmojiStore

    init(store: EmojiStore) { self.store = store }

    static func toneActionID(_ tone: EmojiSkinTone) -> ActionID { ActionID(rawValue: "emoji.skinTone.\(tone.rawValue)") }

    static func toneName(_ tone: EmojiSkinTone) -> String {
        switch tone {
        case .none: "Default"
        case .light: "Light"
        case .mediumLight: "Medium-Light"
        case .medium: "Medium"
        case .mediumDark: "Medium-Dark"
        case .dark: "Dark"
        }
    }

    func actions(for context: ActionContext) -> [Action] {
        let item = context.item
        guard item.kind == EmojiProvider.kind, let shown = item.payload.text, !shown.isEmpty else { return [] }
        let store = self.store
        var list = [
            Action(id: EmojiActions.copyID, title: "Copy to Clipboard", subtitle: "Copies \(shown) and adds it to Recently Used",
                   icon: .symbol("doc.on.doc"), isDefault: true) { ctx in
                EmojiActions.copy(shown, store: store, host: ctx.host)
            },
        ]
        guard let searcher = store.searcher, let entry = searcher.index.entry(for: item.id.key) else { return list }
        let name = EmojiProvider.displayName(entry.name)

        if entry.supportsSkinTone {
            list.append(Action(id: EmojiActions.skinToneID, title: "Choose Skin Tone…",
                               subtitle: "Copies the tone you pick and remembers it for this emoji",
                               icon: .symbol("hand.raised")) { _ in
                guard let searcher = store.searcher else { return .failed("Emoji are not loaded yet") }
                let current = searcher.skinTone(for: entry)
                let forms = searcher.variants(of: entry)
                let tones = EmojiSkinTone.allCases
                guard forms.count == tones.count else { return .failed("\(name) has no skin tones") }
                return .showActions(title: "Skin tone for \(entry.name)", actions: zip(tones, forms).map { tone, form in
                    Action(id: EmojiActions.toneActionID(tone),
                           title: EmojiActions.toneName(tone),
                           subtitle: tone == current ? "Current · Press Return to copy" : "Press Return to copy",
                           icon: .glyph(form)) { ctx in
                        EmojiActions.copy(form, store: store, host: ctx.host)
                    }
                })
            })
        }

        list.append(Action(id: EmojiActions.copyNameID, title: "Copy Name", subtitle: name, icon: .symbol("textformat")) { ctx in
            ctx.host.copyToPasteboard(entry.name)
            return .dismiss
        })

        if searcher.recents(limit: EmojiSearcher.maxRememberedEntries).contains(where: { $0.entry.string == entry.string }) {
            list.append(Action(id: EmojiActions.forgetUseID, title: "Remove from Recently Used",
                               icon: .symbol("clock.arrow.circlepath"), countsAsPick: false) { _ in
                store.searcher?.forgetUse(of: entry.string)
                return .keepOpen          // the query is run again, so the row leaves the recents
            })
        }
        return list
    }

    /// Copy, then tell the kit. The string is the one that was shown or chosen: the tone it
    /// carries becomes this emoji's remembered tone.
    private static func copy(_ string: String, store: EmojiStore, host: any ActionHost) -> ActionOutcome {
        host.copyToPasteboard(string)
        store.searcher?.recordUse(of: string)
        return .dismiss
    }
}

/// The module's page of the settings window.
@MainActor
enum EmojiSettings {
    static let historyProblem = "Recently used emoji could not be read or saved; they are kept until Monocle quits."

    static func pane(store: EmojiStore) -> SettingsPane {
        SettingsPane(id: EmojiModule.moduleName, title: "Emoji", symbol: "face.smiling") {
            let tones = EmojiSkinTone.allCases
            var fields = [
                SettingsField(id: "usage", label: "Search", kind: .info,
                              get: { .string("Type : or “emoji” and a space, then a name. Return copies the emoji.") }),
                SettingsField(id: "defaultSkinTone", label: "Default skin tone",
                              help: "Changing this also resets tones chosen for single emoji.",
                              kind: .choice(tones.map(EmojiActions.toneName)),
                              get: { .string(EmojiActions.toneName(store.searcher?.defaultSkinTone ?? .none)) },
                              set: { value in
                                  guard let name = value.stringValue,
                                        let tone = tones.first(where: { EmojiActions.toneName($0) == name }),
                                        let searcher = store.searcher, searcher.defaultSkinTone != tone else { return }
                                  searcher.setDefaultSkinTone(tone)
                                  store.changed()
                              }),
                SettingsField(id: "clearRecents", label: "Recently used",
                              help: "Forgets which emoji you have used. Skin tone choices are kept.",
                              kind: .button(title: "Clear Recently Used Emoji"),
                              get: { .null },
                              set: { _ in
                                  store.searcher?.clearHistory()
                                  store.changed()
                              }),
            ]
            if store.searcher?.persistenceError != nil {
                fields.append(SettingsField(id: "problem", label: "Problem", kind: .info, get: { .string(historyProblem) }))
            }
            return fields
        }
    }
}
