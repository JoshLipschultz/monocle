import AppKit
import MonocleCore

/// Draws a module's `SettingsField`s with native controls in the standard
/// two-column form. After every change the fields are asked for again, so a
/// field can appear, disappear or change with the state.
@MainActor
final class ModuleFieldsView: FlippedView {
    static let labelWidth: CGFloat = 120
    static let topMargin: CGFloat = 8

    private let fields: () -> [SettingsField]
    private let controlWidth: CGFloat
    private var form: Form?
    /// Controls by field id, for tests and for keeping focus out of rebuilt fields.
    private(set) var controls: [String: NSView] = [:]
    private(set) var currentFields: [SettingsField] = []
    /// How each field's control takes a new value without being rebuilt.
    private var updaters: [String: (JSONValue) -> Void] = [:]
    var onHeightChange: (() -> Void)?

    init(width: CGFloat, fields: @escaping () -> [SettingsField]) {
        self.fields = fields
        controlWidth = width - 2 * PaneMetrics.margin - ModuleFieldsView.labelWidth - PaneMetrics.columnSpacing
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        rebuild()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    var formLabels: [NSTextField] { form?.labels ?? [] }

    /// Height the form needs, margins included.
    var fittingHeight: CGFloat {
        guard let form else { return 0 }
        layoutSubtreeIfNeeded()
        return form.fittingHeight(top: ModuleFieldsView.topMargin)
    }

    func rebuild() {
        form?.grid.removeFromSuperview()
        controls = [:]
        updaters = [:]
        let form = Form(labelWidth: ModuleFieldsView.labelWidth, controlWidth: controlWidth)
        self.form = form
        currentFields = fields()
        if currentFields.isEmpty {
            form.row("", Form.text("Nothing to set here.", width: controlWidth))
        }
        for field in currentFields { add(field, to: form) }
        form.install(in: self, top: ModuleFieldsView.topMargin)
        setFrameSize(NSSize(width: frame.width, height: fittingHeight))
        onHeightChange?()
    }

    private func changed(_ field: SettingsField, _ value: JSONValue) {
        field.set(value)
        sync()
    }

    private static func shape(_ fields: [SettingsField]) -> [String] {
        fields.map { "\($0.id)|\($0.kind)|\($0.label)|\($0.help)" }
    }

    /// Asks for the fields again. While the same fields come back, the controls
    /// only take their new values (so the keyboard focus stays where it is);
    /// when a field appeared, went or changed, the form is built again.
    func sync() {
        let new = fields()
        guard ModuleFieldsView.shape(new) == ModuleFieldsView.shape(currentFields) else {
            // Not inside a control's own action: that control is about to be replaced.
            DispatchQueue.main.async { [weak self] in self?.rebuild() }
            return
        }
        for field in new { updaters[field.id]?(field.get()) }
        resize()
    }

    private func resize() {
        let height = fittingHeight
        guard height != frame.height else { return }
        setFrameSize(NSSize(width: frame.width, height: height))
        onHeightChange?()
    }

    private func add(_ field: SettingsField, to form: Form) {
        let value = field.get()
        switch field.kind {
        case .toggle:
            let box = NSButton(checkboxWithTitle: field.label, target: nil, action: nil)
            box.state = value.boolValue == true ? .on : .off
            // A long sentence wraps under itself instead of being cut off.
            box.cell?.wraps = true
            box.cell?.lineBreakMode = .byWordWrapping
            box.translatesAutoresizingMaskIntoConstraints = false
            if box.intrinsicContentSize.width > controlWidth {
                box.widthAnchor.constraint(equalToConstant: controlWidth).isActive = true
                let height = box.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: controlWidth, height: 1000)).height ?? 18
                box.heightAnchor.constraint(equalToConstant: ceil(height)).isActive = true
            }
            form.onAction(box) { [weak self] c in self?.changed(field, .bool((c as? NSButton)?.state == .on)) }
            form.row("", box)
            controls[field.id] = box
            updaters[field.id] = { [weak box] v in box?.state = v.boolValue == true ? .on : .off }

        case .text(let placeholder):
            let text = NSTextField(string: value.stringValue ?? "")
            text.placeholderString = placeholder
            text.translatesAutoresizingMaskIntoConstraints = false
            text.widthAnchor.constraint(equalToConstant: min(260, controlWidth)).isActive = true
            text.cell?.isScrollable = true
            text.cell?.wraps = false
            form.onAction(text) { [weak self] c in
                guard c.stringValue != (field.get().stringValue ?? "") else { return }
                self?.changed(field, .string(c.stringValue))
            }
            form.row(field.label, text)
            controls[field.id] = text
            updaters[field.id] = { [weak text] v in
                if let text, text.currentEditor() == nil { text.stringValue = v.stringValue ?? "" }
            }

        case .number(let min, let max, let step):
            let number = NSTextField(string: "")
            number.alignment = .right
            number.translatesAutoresizingMaskIntoConstraints = false
            number.widthAnchor.constraint(equalToConstant: 64).isActive = true
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.usesGroupingSeparator = false
            formatter.minimum = NSNumber(value: min)
            formatter.maximum = NSNumber(value: max)
            formatter.maximumFractionDigits = step.rounded() == step ? 0 : 3
            number.formatter = formatter
            number.doubleValue = value.numberValue ?? min
            let stepper = NSStepper()
            stepper.minValue = min
            stepper.maxValue = max
            stepper.increment = step > 0 ? step : 1
            stepper.valueWraps = false
            stepper.doubleValue = value.numberValue ?? min
            let apply: (NSControl) -> Void = { [weak self] c in
                let v = Swift.min(Swift.max(c.doubleValue, min), max)
                guard v != field.get().numberValue else { return }
                self?.changed(field, .number(v))
            }
            form.onAction(number, apply)
            form.onAction(stepper, apply)
            form.row(field.label, hstack([number, stepper], spacing: 4))
            controls[field.id] = number
            updaters[field.id] = { [weak number, weak stepper] v in
                stepper?.doubleValue = v.numberValue ?? min
                if let number, number.currentEditor() == nil { number.doubleValue = v.numberValue ?? min }
            }

        case .choice(let options):
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.addItems(withTitles: options)
            if let current = value.stringValue, options.contains(current) { popup.selectItem(withTitle: current) }
            form.onAction(popup) { [weak self] c in
                guard let title = (c as? NSPopUpButton)?.titleOfSelectedItem, .string(title) != field.get() else { return }
                self?.changed(field, .string(title))
            }
            form.row(field.label, popup)
            controls[field.id] = popup
            updaters[field.id] = { [weak popup] v in
                if let current = v.stringValue, options.contains(current) { popup?.selectItem(withTitle: current) }
            }

        case .table(let columns):
            let rows = (value.arrayValue ?? []).map { ($0.arrayValue ?? []).map { $0.stringValue ?? "" } }
            let editor = TextTableEditor(columns: columns, rows: rows, width: controlWidth)
            // The editor keeps its own rows while it is on screen: a row that was just added is
            // still empty, and a module is free to drop empty rows from what it stores.
            editor.onChange = { [weak self] rows in
                field.set(.array(rows.map { .array($0.map { .string($0) }) }))
                self?.resize()
            }
            form.row(field.label, editor, top: true)
            controls[field.id] = editor

        case .button(let title):
            let button = NSButton(title: title, target: nil, action: nil)
            form.onAction(button) { [weak self] _ in self?.changed(field, .null) }
            // A label that only repeats the button says nothing; the column stays empty then.
            form.row(field.label == title ? "" : field.label, button)
            controls[field.id] = button

        case .info:
            let text = Form.text(value.stringValue ?? "", width: controlWidth)
            text.isSelectable = true
            form.row(field.label, text)
            controls[field.id] = text
            updaters[field.id] = { [weak text] v in text?.stringValue = v.stringValue ?? "" }
        }
        if !field.help.isEmpty { form.note(field.help) }
    }
}

/// A small editable table of text cells: a header, one line of fields per row
/// with a remove button, and an add button. Used for keyword tables.
@MainActor
final class TextTableEditor: NSView {
    private let columns: [String]
    private(set) var rows: [[String]]
    private let width: CGFloat
    private var trampolines: [ActionTrampoline] = []
    private let stack = NSStackView()
    private(set) var fields: [[NSTextField]] = []
    var onChange: (([[String]]) -> Void)?

    init(columns: [String], rows: [[String]], width: CGFloat) {
        self.columns = columns
        self.rows = rows.map { row in (0..<columns.count).map { $0 < row.count ? row[$0] : "" } }
        self.width = width
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: width),
        ])
        build()
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private var cellWidth: CGFloat {
        let n = CGFloat(max(columns.count, 1))
        return floor((width - 28 - 6 * n) / n)
    }

    private func action(_ control: NSControl, _ handler: @escaping (NSControl) -> Void) {
        let t = ActionTrampoline(handler)
        trampolines.append(t)
        control.target = t
        control.action = #selector(ActionTrampoline.fire(_:))
    }

    private func build() {
        trampolines = []
        fields = []
        for v in stack.arrangedSubviews { stack.removeArrangedSubview(v); v.removeFromSuperview() }
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 6
        for name in columns {
            let l = NSTextField(labelWithString: name)
            l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            l.textColor = .secondaryLabelColor
            l.translatesAutoresizingMaskIntoConstraints = false
            l.widthAnchor.constraint(equalToConstant: cellWidth).isActive = true
            header.addArrangedSubview(l)
        }
        stack.addArrangedSubview(header)
        for (r, row) in rows.enumerated() {
            let line = NSStackView()
            line.orientation = .horizontal
            line.alignment = .firstBaseline
            line.spacing = 6
            var lineFields: [NSTextField] = []
            for (c, text) in row.enumerated() {
                let f = NSTextField(string: text)
                f.cell?.isScrollable = true
                f.cell?.wraps = false
                f.translatesAutoresizingMaskIntoConstraints = false
                f.widthAnchor.constraint(equalToConstant: cellWidth).isActive = true
                action(f) { [weak self] control in self?.edit(row: r, column: c, to: control.stringValue) }
                line.addArrangedSubview(f)
                lineFields.append(f)
            }
            let remove = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove") ?? NSImage(),
                                  target: nil, action: nil)
            remove.isBordered = false
            remove.toolTip = "Remove"
            action(remove) { [weak self] _ in self?.removeRow(r) }
            line.addArrangedSubview(remove)
            fields.append(lineFields)
            stack.addArrangedSubview(line)
        }
        // A plus under the list, as on the Index tab and in System Settings' own lists.
        let add = NSButton(image: NSImage(systemSymbolName: "plus", accessibilityDescription: "Add") ?? NSImage(),
                           target: nil, action: nil)
        add.bezelStyle = .smallSquare
        add.controlSize = .small
        add.toolTip = "Add"
        add.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([add.widthAnchor.constraint(equalToConstant: 24), add.heightAnchor.constraint(equalToConstant: 22)])
        action(add) { [weak self] _ in self?.addRow() }
        stack.addArrangedSubview(add)
    }

    func edit(row: Int, column: Int, to text: String) {
        guard rows.indices.contains(row), rows[row].indices.contains(column), rows[row][column] != text else { return }
        rows[row][column] = text
        onChange?(rows)
    }

    func removeRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        rows.remove(at: row)
        build()
        onChange?(rows)
    }

    func addRow() {
        rows.append(Array(repeating: "", count: columns.count))
        build()
        onChange?(rows)
        if let first = fields.last?.first { window?.makeFirstResponder(first) }
    }
}
