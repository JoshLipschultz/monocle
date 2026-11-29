import Foundation
import MonocleCore
import MonocleUI
import TextKit

/// The one subject Instant Send holds, for as long as the launcher shows it (SPEC 20: "never keep
/// it after the panel closes").
///
/// The launcher owns what is on screen (`LauncherController.subject`); this keeps what the subject
/// carries (all of its files, or its text) next to it. Every question asks `liveSubject` first, so
/// once the launcher has dropped the subject (Escape) nothing here acts on it any more, even
/// before `clear()` runs at close.
///
/// For held text it also keeps what was worked out from it (design/WAVE6.md, Stream B): the
/// calculator's answer, asked once in `begin`, and each text transform's result, worked out the
/// first time a row or Return needs it. All of it goes with the subject.
@MainActor
public final class InstantSendSession: HeldSubjectSource {
    /// The launcher's subject now. The app sets it to `{ launcher.subject }`.
    public var liveSubject: @MainActor () -> LauncherSubject? = { nil }
    /// The calculator, asked once per held text (`InstantSend` sets it from the environment).
    var calculate: @MainActor (String) -> CalcAnswer? = { _ in nil }

    private var current: (subject: LauncherSubject, contents: SubjectContents)?
    /// Folder destinations, listed once per subject (the first time an action list asks).
    private var destinations: [URL]?
    private var answer: CalcAnswer?
    /// What `holding` answers while the subject is live, made once in `begin`.
    private var held: HeldSubject?
    /// Transform results of the held text, nil inside when the transform does not apply.
    private var transforms: [TextTransform: String?] = [:]
    /// How many transform results were worked out for this subject. The test seam for the
    /// acceptance "only rows drawn pay" (and that Sort Lines is never sorted to build the list):
    /// one integer add per computed result, read by nothing in the app.
    private(set) var transformComputations = 0

    public init() {}

    /// What `begin` was given, whether or not the launcher still shows it. For tests and the log.
    public var heldSubject: LauncherSubject? { current?.subject }
    public var isHoldingSomething: Bool { current != nil }

    /// Holds `subject` and returns it as the launcher should show it: for text that is a
    /// calculation, with the answer the header shows. `sourceApp` is the name of the app the
    /// text came from (a template's `{app}`).
    @discardableResult
    func begin(_ subject: LauncherSubject, _ contents: SubjectContents, sourceApp: String? = nil) -> LauncherSubject {
        destinations = nil
        transforms = [:]
        transformComputations = 0
        answer = nil
        switch contents {
        case .text(let text): held = .text(text, app: sourceApp)
        case .files(let files): held = .files(InstantSendSubjects.attachments(files), app: sourceApp)
        }
        var shown = subject
        if case .text(let text) = contents, let found = calculate(text) {
            answer = found
            shown = LauncherSubject(item: subject.item, title: subject.title, files: subject.files, answer: found.display)
        }
        current = (shown, contents)
        return shown
    }

    /// The panel closed: the subject, its contents and anything listed for it go.
    public func clear() {
        current = nil
        destinations = nil
        answer = nil
        held = nil
        transforms = [:]
    }

    /// The contents of the subject the launcher shows now, or nil.
    public var liveContents: SubjectContents? {
        guard let current, let live = liveSubject(), live.item.id == current.subject.item.id else { return nil }
        return current.contents
    }

    /// The calculator's answer for the held text while the launcher shows it.
    public var liveAnswer: CalcAnswer? { liveContents == nil ? nil : answer }

    /// The contents behind `item` when it is the live subject; nil for any other item.
    public func contents(for item: Item) -> SubjectContents? {
        guard item.id.provider == InstantSendIDs.provider, let current, current.subject.item.id == item.id else { return nil }
        return liveContents
    }

    /// `HeldSubjectSource`: what the launcher holds now, for MonocleAI's template rows.
    /// Read on keystrokes while something is held: a stored value behind the live check.
    public var holding: HeldSubject? { liveContents == nil ? nil : held }

    func folderDestinations(_ list: () -> [URL]) -> [URL] {
        if let destinations { return destinations }
        let fresh = list()
        if current != nil { destinations = fresh }
        return fresh
    }

    /// The locale transforms follow (case mapping, line order), the user's as it changes.
    static let transformLocale = Locale.autoupdatingCurrent

    /// The transform's result for the held text, worked out once per subject.
    func transformResult(_ transform: TextTransform, of text: String) -> String? {
        if let known = transforms[transform] { return known }
        transformComputations += 1
        let result = transform.apply(to: text, locale: InstantSendSession.transformLocale)
        if current != nil { transforms[transform] = .some(result) }
        return result
    }
}
