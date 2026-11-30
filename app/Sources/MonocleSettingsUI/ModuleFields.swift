import AppKit
import Observation
import SwiftUI
import MonocleCore

/// A module's `SettingsField`s as a grouped form. After every change the fields are asked for
/// again, so a field can appear, disappear or change with the state.
///
/// The fields are grouped into sections (`groups`): a page's leading switch stands alone with its
/// help as the footnote (unless more switches follow it); each list (`.applicationList`, `.table`) is a section of its own, titled
/// by its label; everything else shares a section, each row with its help as a second line.
@MainActor
@Observable
final class ModuleFieldsModel {
    struct Group: Identifiable {
        var id: String
        var header: String?
        var fields: [SettingsField]
        var footer: String?
    }

    @ObservationIgnored private let fields: () -> [SettingsField]
    @ObservationIgnored let services: ModuleFieldServices
    /// The window an open panel or a question is attached to; nil off screen.
    @ObservationIgnored var window: () -> NSWindow? = { nil }

    /// The fields as last read.
    private(set) var currentFields: [SettingsField] = []
    /// Each field's value as last read.
    private(set) var values: [String: JSONValue] = [:]
    /// How often the page was laid out again because a field appeared, went or changed.
    private(set) var rebuilds = 0
    /// How often the fields were read.
    private(set) var reads = 0
    /// What is being typed into a text or number field, by field id; written on Return or when the field is left.
    var drafts: [String: String] = [:]
    /// A table's rows as edited. The table keeps its own rows while it is on screen: a row that
    /// was just added is still empty, and a module is free to drop empty rows from what it stores.
    private(set) var tables: [String: [[String]]] = [:]
    /// The selected row of a list, by field id (a bundle identifier, or a table row's index).
    var listSelection: [String: String] = [:]
    /// What a `.hotkey` field's recorder said last (a refused key), by field id, until it is cleared.
    private(set) var recorderMessages: [String: String] = [:]
    /// The recorder of each `.hotkey` field, made the first time it is drawn.
    @ObservationIgnored private var recorders: [String: HotkeyRecorderControl] = [:]

    init(services: ModuleFieldServices = .inert, fields: @escaping () -> [SettingsField]) {
        self.fields = fields
        self.services = services
        sync()
    }

    private static func shape(_ fields: [SettingsField]) -> [String] {
        fields.map { "\($0.id)|\($0.kind)|\($0.label)|\($0.help)" }
    }

    private func rebuild(_ new: [SettingsField]) {
        currentFields = new
        rebuilds += 1
        tables = [:]
        for field in new {
            if case .table(let columns) = field.kind { tables[field.id] = ModuleFieldsModel.rows(field.get(), columns: columns.count) }
        }
        listSelection = listSelection.filter { id, _ in new.contains { $0.id == id } }
    }

    /// Asks for the fields again. While the same fields come back only their values change (a
    /// text being typed and a table being edited stay as they are); when a field appeared, went
    /// or changed, the page is laid out again.
    func sync() {
        reads += 1
        let new = fields()
        if ModuleFieldsModel.shape(new) != ModuleFieldsModel.shape(currentFields) { rebuild(new) } else { currentFields = new }
        values = Dictionary(new.map { ($0.id, $0.get()) }, uniquingKeysWith: { a, _ in a })
        for (id, recorder) in recorders where !recorder.isRecording { recorder.setChord(chord(id)) }
    }

    // MARK: Shortcuts

    /// A `.hotkey` field's chord, or nil for none.
    func chord(_ id: String) -> HotkeyChord? { value(id).decoded(as: HotkeyChord.self) }

    /// The recorder of a `.hotkey` field: it pauses every Monocle shortcut while it listens,
    /// writes the chord (or `.null` from its clear button) through the field, and asks the
    /// field whether a chord is refused.
    func recorder(_ id: String) -> HotkeyRecorderControl {
        if let recorder = recorders[id] { return recorder }
        let recorder = HotkeyRecorderControl(chord: chord(id), clearsTo: nil, keyName: services.keyName)
        let hotkey = services.hotkey
        recorder.onRecordingChange = { recording in
            if recording { hotkey()?.suspend() } else { hotkey()?.resume() }
        }
        recorder.onCommit = { [weak self] chord in
            guard let self, let v = JSONValue(encoding: chord) else { return }
            self.set(id, v)
        }
        recorder.onClear = { [weak self] in self?.set(id, .null) }
        recorder.onMessage = { [weak self] message in self?.recorderMessages[id] = message }
        recorder.refuse = { [weak self] chord in self?.field(id)?.refuse?(chord) }
        recorders[id] = recorder
        return recorder
    }

    func value(_ id: String) -> JSONValue { values[id] ?? .null }

    func field(_ id: String) -> SettingsField? { currentFields.first { $0.id == id } }

    /// The sections the page is drawn in.
    var groups: [Group] {
        var out: [Group] = []
        var plain: [SettingsField] = []
        func flush() {
            if !plain.isEmpty { out.append(Group(id: "fields-\(out.count)", header: nil, fields: plain, footer: nil)) }
            plain = []
        }
        for (i, field) in currentFields.enumerated() {
            switch field.kind {
            // The page's main switch: the first field, a switch, not followed by more switches
            // (a page that is a list of switches keeps them together).
            case .toggle where i == 0 && !(currentFields.count > 1 && currentFields[1].kind == .toggle):
                out.append(Group(id: field.id, header: nil, fields: [field], footer: field.help.isEmpty ? nil : field.help))
            case .applicationList, .table:
                flush()
                out.append(Group(id: field.id, header: field.label.isEmpty ? nil : field.label, fields: [field],
                                 footer: field.help.isEmpty ? nil : field.help))
            default:
                plain.append(field)
            }
        }
        flush()
        return out
    }

    // MARK: Changes

    func set(_ id: String, _ value: JSONValue) {
        guard let field = field(id) else { return }
        field.set(value)
        sync()
    }

    /// Writes whatever is still being typed: the page is going away (another feature was
    /// selected, the window closed) and a half-typed value is kept, as Return would.
    func commitAllDrafts() {
        for id in Array(drafts.keys) { commitText(id) }
    }

    /// Return in a text field, or the field was left.
    func commitText(_ id: String) {
        guard let field = field(id), let text = drafts.removeValue(forKey: id) else { return }
        switch field.kind {
        case .text:
            if text != (value(id).stringValue ?? "") { set(id, .string(text)) }
        case .number(let min, let max, _):
            let parsed = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ""))
            guard let parsed else { return }
            let clamped = Swift.min(Swift.max(parsed, min), max)
            if clamped != value(id).numberValue { set(id, .number(clamped)) }
        default:
            break
        }
    }

    /// The number a stepper moved to, kept within the field's range.
    func step(_ id: String, to v: Double) {
        guard let field = field(id), case .number(let min, let max, _) = field.kind else { return }
        let clamped = Swift.min(Swift.max(v, min), max)
        drafts[id] = nil
        if clamped != value(id).numberValue { set(id, .number(clamped)) }
    }

    /// A button was pressed. One that deletes or resets something asks first; the question is
    /// read now (it may count what is about to go), and `set` runs only on a yes.
    func press(_ id: String) {
        // The page may have changed since the button was drawn: ask the field as it is now.
        guard let current = fields().first(where: { $0.id == id }) ?? field(id) else { return }
        guard let question = current.confirmation else {
            run(current)
            return
        }
        services.confirmer.confirm(question, attachedTo: window()) { [weak self] yes in
            if yes { self?.run(current) }
        }
    }

    /// Runs a button, then reads the fields again, and any table whose stored value the button
    /// changed (Restore Defaults): tables otherwise keep their rows while on screen, so a row
    /// just added and not yet filled in elsewhere on the page stays.
    private func run(_ button: SettingsField) {
        let before = Dictionary(uniqueKeysWithValues: currentFields.compactMap { field -> (String, JSONValue)? in
            if case .table = field.kind { return (field.id, field.get()) }
            return nil
        })
        button.set(.null)
        sync()
        for field in currentFields {
            guard case .table(let columns) = field.kind else { continue }
            let now = field.get()
            if before[field.id] != now { tables[field.id] = ModuleFieldsModel.rows(now, columns: columns.count) }
        }
    }

    // MARK: One application

    struct ApplicationDisplay: Equatable {
        var name: String
        var icon: NSImage?
        /// The application is not where the field says (shown with an outlined icon).
        var isMissing: Bool
        var toolTip: String?
        /// Another application than the default is set: Use Default is offered.
        var isSet: Bool
    }

    func application(_ id: String) -> ApplicationDisplay {
        guard let field = field(id), case .application(let placeholder) = field.kind else {
            return ApplicationDisplay(name: "", icon: nil, isMissing: false, toolTip: nil, isSet: false)
        }
        let path = value(id).stringValue ?? ""
        let catalog = services.applications
        func bareName(_ p: String) -> String {
            var name = (p as NSString).lastPathComponent
            if name.hasSuffix(".app") { name.removeLast(4) }
            return name.isEmpty ? p : name
        }
        if path.isEmpty {
            // None chosen: the default application, drawn as itself. A placeholder that is a path names it.
            if placeholder.contains("/"), let app = catalog.application(path: placeholder) {
                return ApplicationDisplay(name: app.name, icon: app.icon, isMissing: false, toolTip: placeholder, isSet: false)
            }
            return ApplicationDisplay(name: bareName(placeholder), icon: nil, isMissing: false,
                                      toolTip: placeholder.contains("/") ? placeholder : nil, isSet: false)
        }
        if let app = catalog.application(path: path) {
            return ApplicationDisplay(name: app.name, icon: app.icon, isMissing: false, toolTip: path, isSet: true)
        }
        return ApplicationDisplay(name: bareName(path), icon: nil, isMissing: true, toolTip: path, isSet: true)
    }

    func chooseApplication(_ id: String) {
        services.applications.chooseApplications(attachedTo: window(), allowsMultiple: false) { [weak self] apps in
            if let app = apps.first { self?.set(id, .string(app.path)) }
        }
    }

    func useDefaultApplication(_ id: String) { set(id, .string("")) }

    // MARK: A list of applications

    func bundleIDs(_ id: String) -> [String] { (value(id).arrayValue ?? []).compactMap(\.stringValue) }

    func applicationRows(_ id: String) -> [ListRow] {
        ApplicationFields.rows(bundleIDs: bundleIDs(id), catalog: services.applications)
    }

    func addApplications(_ id: String) {
        services.applications.chooseApplications(attachedTo: window(), allowsMultiple: true) { [weak self] apps in
            self?.add(apps, to: id)
        }
    }

    func add(_ apps: [ApplicationInfo], to id: String) {
        let before = bundleIDs(id)
        let after = ApplicationFields.adding(apps, to: before)
        guard after != before else { return }
        set(id, .array(after.map { .string($0) }))
        listSelection[id] = after.last
    }

    /// Takes an app off the list. Nothing is done to the app itself, so there is nothing to confirm.
    func removeSelectedApplication(_ id: String) {
        var ids = bundleIDs(id)
        guard let selected = listSelection[id], let index = ids.firstIndex(of: selected) else { return }
        ids.remove(at: index)
        set(id, .array(ids.map { .string($0) }))
        listSelection[id] = ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }

    // MARK: A table of text

    static func rows(_ value: JSONValue, columns: Int) -> [[String]] {
        (value.arrayValue ?? []).map { row in
            let cells = (row.arrayValue ?? []).map { $0.stringValue ?? "" }
            return (0..<columns).map { $0 < cells.count ? cells[$0] : "" }
        }
    }

    private func writeTable(_ id: String) {
        guard let field = field(id), let rows = tables[id] else { return }
        field.set(.array(rows.map { .array($0.map { .string($0) }) }))
        // The other fields of the page are read again (a status line about a row); the table keeps its rows.
        sync()
    }

    func editCell(_ id: String, row: Int, column: Int, to text: String) {
        guard var rows = tables[id], rows.indices.contains(row), rows[row].indices.contains(column), rows[row][column] != text else { return }
        rows[row][column] = text
        tables[id] = rows
        writeTable(id)
    }

    func addRow(_ id: String) {
        guard let field = field(id), case .table(let columns) = field.kind else { return }
        tables[id, default: []].append(columns.indices.map { field.choiceColumns[$0]?.first ?? "" })
        listSelection[id] = String((tables[id]?.count ?? 1) - 1)
        writeTable(id)
    }

    func removeRow(_ id: String, _ row: Int) {
        guard var rows = tables[id], rows.indices.contains(row) else { return }
        rows.remove(at: row)
        tables[id] = rows
        listSelection[id] = rows.isEmpty ? nil : String(min(row, rows.count - 1))
        writeTable(id)
    }

    func removeSelectedRow(_ id: String) {
        guard let s = listSelection[id], let row = Int(s) else { return }
        removeRow(id, row)
    }
}

/// How wide each column of a table of text is: every column but the widest takes what its
/// longest text needs, and the widest (a URL) takes what is left, never less than three tenths
/// of the table. When that does not fit, the columns share the width equally.
enum TableColumnLayout {
    static func widths(natural: [CGFloat], available: CGFloat) -> [CGFloat] {
        let n = natural.count
        guard n > 0 else { return [] }
        guard n > 1 else { return [floor(available)] }
        // The widest column; of equally wide ones the last.
        let widest = natural.indices.max { (natural[$0], $0) < (natural[$1], $1) }!
        var out = natural.map { max($0, 44) }
        let others = out.indices.filter { $0 != widest }.reduce(CGFloat(0)) { $0 + out[$1] }
        let least = min(natural[widest], max(available * 0.3, 60))
        guard others + least <= available else { return [CGFloat](repeating: floor(available / CGFloat(n)), count: n) }
        out[widest] = floor(available - others)
        return out
    }

    /// The natural widths of `columns` holding `rows`, in the form's fonts.
    static func natural(columns: [String], rows: [[String]]) -> [CGFloat] {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        var natural = columns.map { ceil(($0 as NSString).size(withAttributes: [.font: small]).width) + 4 }
        for row in rows {
            for (c, text) in row.enumerated() where c < natural.count {
                // A text field needs its bezel and a little air around the text.
                natural[c] = max(natural[c], ceil((text as NSString).size(withAttributes: [.font: font]).width) + 18)
            }
        }
        return natural
    }
}

// MARK: Views

extension ModuleFieldsModel {
    /// The whole page in a view as tall as its content, for a picture of a page longer than the tab.
    func wholePageView(title: String?) -> NSView {
        let host = NSHostingView(rootView: ModuleFieldsPage(model: self, title: title))
        host.frame.size = host.fittingSize
        return host
    }
}

/// A module's page on its own, as tall as its content: for a picture of the whole page.
struct ModuleFieldsPage: View {
    var model: ModuleFieldsModel
    var title: String?
    var width: CGFloat = PaneMetrics.featuresSize.width - PaneMetrics.featureListWidth - 1
    var body: some View {
        Form { ModuleFieldsSections(model: model, title: title) }.paneForm(width: width)
    }
}

/// The sections of a module's page, for use inside a `Form`.
struct ModuleFieldsSections: View {
    @Bindable var model: ModuleFieldsModel
    /// The page's tile and name above its first section.
    var title: String?
    var symbol: String?
    var tint: Color = .gray
    @FocusState private var focus: String?

    var body: some View {
        let groups = model.groups
        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
            Section {
                ForEach(group.fields, id: \.id) { field in row(field, standalone: group.fields.count == 1 && group.footer != nil) }
            } header: {
                if index == 0, let title {
                    HStack(spacing: 8) {
                        if let symbol { SymbolTile(symbol: symbol, color: tint, side: 24) }
                        Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    }
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                } else if let header = group.header {
                    Text(header)
                }
            } footer: {
                if let footer = group.footer { NoteText(text: footer) }
            }
        }
        .onChange(of: focus) { old, _ in
            if let old { model.commitText(old) }
        }
    }

    /// One field. `standalone`: its help is the section's footnote, not a second line.
    @ViewBuilder
    private func row(_ field: SettingsField, standalone: Bool) -> some View {
        let detail = standalone ? "" : field.help
        switch field.kind {
        case .toggle:
            Toggle(isOn: Binding(get: { model.value(field.id).boolValue == true }, set: { model.set(field.id, .bool($0)) })) {
                RowLabel(title: field.label, detail: detail)
            }
            .settingsSwitch()

        case .text(let placeholder):
            LabeledContent {
                TextField(field.label, text: textBinding(field), prompt: Text(placeholder))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
                    .focused($focus, equals: field.id)
                    .onSubmit { model.commitText(field.id) }
            } label: {
                RowLabel(title: field.label, detail: detail)
            }

        case .number(let min, let max, let step):
            LabeledContent {
                HStack(spacing: 4) {
                    TextField(field.label, text: textBinding(field))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                        .focused($focus, equals: field.id)
                        .onSubmit { model.commitText(field.id) }
                    Stepper(field.label, value: Binding(get: { model.value(field.id).numberValue ?? min },
                                                        set: { model.step(field.id, to: $0) }),
                            in: min...max, step: step > 0 ? step : 1)
                        .labelsHidden()
                }
            } label: {
                RowLabel(title: field.label, detail: detail)
            }

        case .choice(let options):
            Picker(selection: Binding(get: { model.value(field.id).stringValue ?? "" }, set: { model.set(field.id, .string($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            } label: {
                RowLabel(title: field.label, detail: detail)
            }

        case .info:
            infoRow(field, detail: detail)

        case .button(let title):
            if field.label.isEmpty || field.label == title {
                HStack(alignment: .center) {
                    if !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(title) { model.press(field.id) }
                }
            } else {
                LabeledContent {
                    Button(title) { model.press(field.id) }
                } label: {
                    RowLabel(title: field.label, detail: detail)
                }
            }

        case .application:
            let app = model.application(field.id)
            LabeledContent {
                HStack(spacing: 6) {
                    ApplicationIcon(icon: app.icon, missing: app.isMissing)
                    Text(app.name).lineLimit(1).truncationMode(.middle).help(app.toolTip ?? "")
                    Button("Choose…") { model.chooseApplication(field.id) }
                    if app.isSet { Button("Use Default") { model.useDefaultApplication(field.id) } }
                }
            } label: {
                RowLabel(title: field.label, detail: detail)
            }

        case .applicationList:
            ApplicationListRows(model: model, id: field.id)

        case .table(let columns):
            TableRows(model: model, id: field.id, columns: columns)

        case .hotkey:
            let message = model.recorderMessages[field.id]
            HStack {
                RowLabel(title: field.label, detail: message ?? detail, isProblem: message != nil || field.isProblem)
                Spacer(minLength: 12)
                RecorderField(control: model.recorder(field.id))
                    .frame(width: HotkeyRecorderControl.size.width, height: HotkeyRecorderControl.size.height)
            }
        }
    }

    private func textBinding(_ field: SettingsField) -> Binding<String> {
        Binding(get: {
            if let draft = model.drafts[field.id] { return draft }
            let v = model.value(field.id)
            if case .number(_, _, let step) = field.kind, let n = v.numberValue {
                return step.rounded() == step && n.rounded() == n ? String(Int(n)) : String(n)
            }
            return v.stringValue ?? ""
        }, set: { model.drafts[field.id] = $0 })
    }

    @ViewBuilder
    private func infoRow(_ field: SettingsField, detail: String) -> some View {
        let text = model.value(field.id).stringValue ?? ""
        let isProblem = ["problem", "last problem"].contains(field.label.lowercased())
        if field.label.isEmpty {
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if isProblem {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                ProblemMark()
                Text(text).foregroundStyle(Color(nsColor: .systemRed)).fixedSize(horizontal: false, vertical: true)
            }
            .help(field.label)
        } else {
            LabeledContent {
                Text(text)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } label: {
                RowLabel(title: field.label, detail: detail)
            }
        }
    }
}

/// An application's icon in a row, or an outline when the application is not on this Mac.
struct ApplicationIcon: View {
    var icon: NSImage?
    var missing = false
    var body: some View {
        if let icon {
            Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
        } else if missing {
            Image(systemName: "app.dashed").foregroundStyle(.tertiary).frame(width: 16, height: 16)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(for: .applicationBundle)).resizable().frame(width: 16, height: 16)
        }
    }
}

/// A list of applications as rows of its section, with + and − along the bottom.
struct ApplicationListRows: View {
    @Bindable var model: ModuleFieldsModel
    var id: String

    var body: some View {
        let rows = model.applicationRows(id)
        if rows.isEmpty {
            Text("No apps. Click + to add one.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 6)
        }
        ForEach(rows, id: \.id) { row in
            let selected = model.listSelection[id] == row.id
            SelectableRow(isSelected: selected, select: { model.listSelection[id] = row.id }) {
                HStack(spacing: 8) {
                    ApplicationIcon(icon: row.image, missing: row.image == nil)
                    Text(row.title).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if !row.detail.isEmpty {
                        Text(row.detail)
                            .foregroundStyle(selected ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
                    }
                }
            }
            .help(row.toolTip ?? "")
        }
        PlusMinusBar(addHelp: "Add App…", removeHelp: "Remove App", canRemove: model.listSelection[id] != nil,
                     add: { model.addApplications(id) }, remove: { model.removeSelectedApplication(id) }) { EmptyView() }
    }
}

/// A table of text fields as rows of its section, with column titles and + and − along the bottom.
struct TableRows: View {
    @Bindable var model: ModuleFieldsModel
    var id: String
    var columns: [String]

    /// The room the cells share inside a section of the Features tab: the form beside the
    /// sidebar, less the grouped form's margins and the section's insets (90 pt).
    static let available: CGFloat = PaneMetrics.featuresSize.width - PaneMetrics.featureListWidth - 1 - 90

    static func width(_ widths: [CGFloat], _ c: Int) -> CGFloat { widths.indices.contains(c) ? widths[c] : 60 }

    var body: some View {
        let rows = model.tables[id] ?? []
        let gaps = CGFloat(max(columns.count - 1, 0)) * 8
        let widths = TableColumnLayout.widths(natural: TableColumnLayout.natural(columns: columns, rows: rows),
                                              available: TableRows.available - gaps)
        ColumnTitles {
            ForEach(Array(columns.enumerated()), id: \.offset) { c, title in
                Text(title).frame(width: TableRows.width(widths, c), alignment: .leading)
            }
        }
        ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
            SelectableRow(isSelected: model.listSelection[id] == String(r), select: { model.listSelection[id] = String(r) }) {
                HStack(spacing: 8) {
                    ForEach(Array(row.enumerated()), id: \.offset) { c, text in
                        let title = columns.indices.contains(c) ? columns[c] : ""
                        let binding = Binding(get: { text }, set: { model.editCell(id, row: r, column: c, to: $0) })
                        let field = model.field(id)
                        Group {
                            if let choices = field?.choiceColumns[c] {
                                // Fixed choices (a template's Assistant) as a pop-up menu, as System Settings does.
                                Picker(title, selection: binding) {
                                    ForEach(choices, id: \.self) { Text($0).tag($0) }
                                }
                                .pickerStyle(.menu)
                            } else if field?.multilineColumns.contains(c) == true {
                                // A multi-line column (a prompt template) grows with its text, up to six
                                // lines; Option-Return starts a new line, as the placeholder says.
                                TextField(title + " (\u{2325}Return for a new line)", text: binding, axis: .vertical)
                                    .lineLimit(1...6)
                                    .textFieldStyle(.roundedBorder)
                            } else {
                                TextField(title, text: binding).truncationMode(.middle).textFieldStyle(.roundedBorder)
                            }
                        }
                        .labelsHidden()
                        .frame(width: TableRows.width(widths, c))
                        .help(text)
                    }
                }
            }
        }
        PlusMinusBar(addHelp: "Add Row", removeHelp: "Remove Row", canRemove: model.listSelection[id] != nil,
                     add: { model.addRow(id) }, remove: { model.removeSelectedRow(id) }) { EmptyView() }
    }
}
