import XCTest
import MonocleCore
@testable import MonocleSettingsUI

/// The Prompts table's needs (design/WAVE6.md "prompt-templates"): multi-line template cells, and
/// a button that changes a table (Restore Defaults) shows the table as it now is.
@MainActor
final class PromptTableTests: XCTestCase {
    private var stored: [[String]] = [["Explain", "Explain:\n\n{text}"]]
    private var other: [[String]] = []
    private let defaults: [[String]] = [["Summarise", "Summarise:\n\n{text}"], ["Explain", "Explain:\n\n{text}"]]

    private func fields() -> [SettingsField] {
        [SettingsField(id: "prompts", label: "Prompts", kind: .table(columns: ["Name", "Template"]), multilineColumns: [1],
                       get: { [unowned self] in .array(stored.map { .array($0.map { .string($0) }) }) },
                       set: { [unowned self] v in
                           stored = (v.arrayValue ?? []).map { ($0.arrayValue ?? []).compactMap(\.stringValue) }
                       }),
         SettingsField(id: "other", label: "Other", kind: .table(columns: ["Word", "Kind"]), choiceColumns: [1: ["Noun", "Verb"]],
                       get: { [unowned self] in .array(other.map { .array($0.map { .string($0) }) }) },
                       set: { [unowned self] v in
                           // Like the Prompts table, a row with nothing typed is not stored.
                           other = (v.arrayValue ?? []).map { ($0.arrayValue ?? []).compactMap(\.stringValue) }.filter { $0[0] != "" }
                       }),
         SettingsField(id: "restore", label: "Built-in prompts", kind: .button(title: "Restore Defaults…"),
                       confirmation: SettingsConfirmation(message: "Restore?", detail: "", button: "Restore"),
                       get: { .null }, set: { [unowned self] _ in stored = defaults })]
    }

    func testATemplateCellKeepsItsLineBreaks() {
        let page = ModuleFieldsModel(fields: fields)
        XCTAssertEqual(page.field("prompts")?.multilineColumns, [1])
        page.editCell("prompts", row: 0, column: 1, to: "Explain simply:\n\n{text}")
        XCTAssertEqual(stored, [["Explain", "Explain simply:\n\n{text}"]])
    }

    func testRestoreDefaultsRedrawsTheTable() {
        let confirmer = FakeConfirmer()
        confirmer.answer = true
        let page = ModuleFieldsModel(services: ModuleFieldServices(applications: NoApplications(), confirmer: confirmer), fields: fields)
        XCTAssertEqual(page.tables["prompts"]?.count, 1)
        page.press("restore")
        XCTAssertEqual(confirmer.asked.map(\.message), ["Restore?"])
        XCTAssertEqual(page.tables["prompts"], defaults, "the table shows the restored rows at once")
    }

    /// A button reloads only the table it changed: a row just added to another table, not yet
    /// filled in (so not stored), stays on screen.
    func testAnUnfilledRowInAnotherTableSurvivesTheButton() {
        let confirmer = FakeConfirmer()
        confirmer.answer = true
        let page = ModuleFieldsModel(services: ModuleFieldServices(applications: NoApplications(), confirmer: confirmer), fields: fields)
        page.addRow("other")
        XCTAssertEqual(page.tables["other"], [["", "Noun"]], "a choice column starts on its first choice")
        page.press("restore")
        XCTAssertEqual(page.tables["prompts"], defaults)
        XCTAssertEqual(page.tables["other"], [["", "Noun"]])
    }

    func testARefusedRestoreChangesNothing() {
        let page = ModuleFieldsModel(services: ModuleFieldServices(applications: NoApplications(), confirmer: FakeConfirmer()),
                                     fields: fields)
        page.press("restore")
        XCTAssertEqual(page.tables["prompts"], [["Explain", "Explain:\n\n{text}"]])
    }
}
