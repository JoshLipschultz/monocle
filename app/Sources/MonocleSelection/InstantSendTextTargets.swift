import Foundation
import MonocleCore
import TextKit

// What Instant Send offers for held text (design/WAVE6.md, Stream B): the calculator's answer as
// the first row and the header's name, and the Tab list of copies, prompt templates, transforms,
// Large Type, Speak and Save. Return copies everywhere: writing a result back into the app in
// front (Replace Selection) waits for the owner (SPEC 24), so ⌥Return, which arrives as Return,
// copies too and the rows say so.

/// Ids of the held-text rows.
enum HeldTextIDs {
    /// The provider of the answer row (its own id: the subject's provider is "instantSend").
    static let answerProvider: ProviderID = "instantSend.answer"
    static let answerItem = ItemID(provider: answerProvider, key: "answer")
    static let copyResult: ActionID = "instantSend.copyResult"
    static let copyPlain: ActionID = "instantSend.copyPlainResult"
    static let copyExpression: ActionID = "instantSend.copyExpressionAndResult"
    static let largeType: ActionID = "instantSend.largeType"
    static let speak: ActionID = "instantSend.speak"
    static let saveText: ActionID = "instantSend.saveText"
    static func transform(_ t: TextTransform) -> ActionID { ActionID(rawValue: "instantSend.transform:" + t.rawValue) }
}

/// The held answer as the first row of the empty field: a `.calculation` row, the inline-answer
/// kind (SPEC 20), so it is selected and Return copies it. Only while the launcher shows held text
/// with an answer, and only before anything is typed (typing searches for a destination).
@MainActor
final class HeldAnswerProvider: Provider {
    let id = HeldTextIDs.answerProvider
    private let session: InstantSendSession

    init(session: InstantSendSession) { self.session = session }

    /// What the row says under its answer: the expression, how old the rates are when that
    /// matters, and that Return copies (nothing is written back into the app).
    static func subtitle(_ answer: CalcAnswer) -> String {
        ([answer.prettyExpression] + (answer.ratesNote.map { [$0] } ?? []) + ["Return copies"]).joined(separator: " \u{00B7} ")
    }

    func row(_ answer: CalcAnswer) -> Item {
        Item(id: HeldTextIDs.answerItem, kind: .calculation, title: answer.display, subtitle: HeldAnswerProvider.subtitle(answer),
             icon: .symbol("equal.square"), payload: .text(answer.plain))
    }

    func query(_ query: Query, into results: inout [Candidate]) {
        // The keystroke check is the empty test: nothing else runs once something is typed.
        guard query.text.isEmpty, query.keyword == nil, let answer = session.liveAnswer else { return }
        results.append(Candidate(item: row(answer), score: ScoreScale.prefixMatch(queryLength: 1), pin: PinLevel.answer))
    }

    func item(for id: ItemID) -> Item? {
        guard id == HeldTextIDs.answerItem, let answer = session.liveAnswer else { return nil }
        return row(answer)
    }
}

@MainActor
enum InstantSendTextTargets {
    /// Return on the answer row while text is held: copy the answer as shown, and hide. Not a
    /// pick: the row is the hold's own.
    static func copyAnswer(_ answer: CalcAnswer) -> Action {
        copy(answer.display, id: HeldTextIDs.copyResult, title: "Copy Result", isDefault: true)
    }

    /// The held text's own rows after Copy: the answer's copies, the prompt templates (and Ask
    /// Claude), the transforms whose result changes the text, then Large Type, Speak and Save.
    /// `ask` is the plain "Ask Claude" row, kept with the templates.
    static func actions(text: String, session: InstantSendSession, environment: InstantSendEnvironment, ask: Action?) -> [Action] {
        var list: [Action] = []
        if let answer = session.liveAnswer { list += answerCopies(answer) }
        if let held = session.holding { list += environment.templateActions(held) }
        if let ask { list.append(ask) }
        list += transforms(text, session: session)
        list.append(Action(id: HeldTextIDs.largeType, title: "Large Type", icon: .symbol("textformat.size"),
                           countsAsPick: false) { ctx in
            ctx.host.showLargeType(text)
            return .dismiss
        })
        list.append(Action(id: HeldTextIDs.speak, title: "Speak", icon: .symbol("speaker.wave.2"), countsAsPick: false) { ctx in
            ctx.host.speak(text)
            return .dismiss
        })
        list.append(Action(id: HeldTextIDs.saveText, title: "Save as Text File\u{2026}", icon: .symbol("square.and.arrow.down"),
                           countsAsPick: false) { ctx in
            ctx.host.saveText(text, suggestedName: TextSnippets.suggestedFileName(for: text))
            return .dismiss
        })
        return list
    }

    /// Copy Result, Copy Without Formatting (only when it differs) and Copy Expression and
    /// Result, each showing what it copies.
    static func answerCopies(_ answer: CalcAnswer) -> [Action] {
        var list = [copy(answer.display, id: HeldTextIDs.copyResult, title: "Copy Result")]
        if answer.plain != answer.display {
            list.append(copy(answer.plain, id: HeldTextIDs.copyPlain, title: "Copy Without Formatting"))
        }
        list.append(copy(answer.expressionAndResult, id: HeldTextIDs.copyExpression, title: "Copy Expression and Result"))
        return list
    }

    private static func copy(_ string: String, id: ActionID, title: String, isDefault: Bool = false) -> Action {
        Action(id: id, title: title, icon: .symbol("doc.on.doc"), isDefault: isDefault, countsAsPick: false,
               detail: ActionDetail(text: string)) { ctx in
            ctx.host.copyToPasteboard(string)
            return .dismiss
        }
    }

    /// Held text longer than this gets no transforms: a whole document is not "a selection to
    /// clean up". Within it every row is decided when Tab builds the list, each by one linear
    /// pass: measured in a release build at this length, 0.9 ms for prose and 1.5 ms at most for
    /// 2,500 short lines (SPEC 14's 4 ms budget, paid once per Tab, not per keystroke).
    static let transformLimit = 10_000

    /// One row per transform whose result would change the text. A transform that can only be
    /// decided by its result (a decode, JSON, a case change) is worked out now, so a row that does
    /// nothing never shows; every other one has an exact `mayApply`, and its result is worked out
    /// when the row is drawn (`ActionDetail`) or run, and kept for the subject.
    static func transforms(_ text: String, session: InstantSendSession) -> [Action] {
        guard text.utf16.count <= transformLimit else { return [] }
        var list: [Action] = []
        for transform in TextTransform.allCases where transform.mayApply(to: text, locale: InstantSendSession.transformLocale) {
            if transform.needsResultToDecide, session.transformResult(transform, of: text) == nil { continue }
            let title = transform.title
            list.append(Action(id: HeldTextIDs.transform(transform), title: title, icon: .symbol(transform.symbol),
                               countsAsPick: false, detail: ActionDetail {
                                   session.transformResult(transform, of: text).map { TextSnippets.oneLine($0) } ?? ""
                               }) { ctx in
                // Listed rows always have a result (decided now, or an exact `mayApply`).
                guard let result = session.transformResult(transform, of: text) else {
                    return .failed("\(title) changes nothing in the text")
                }
                ctx.host.copyToPasteboard(result)
                return .dismiss
            })
        }
        return list
    }
}
