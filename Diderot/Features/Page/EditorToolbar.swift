import SwiftUI
import DocmostKit

/// Editor keyboard toolbar. No pop-up menus (on device they hide behind the keyboard): "Block type", a code block's
/// "Language", "Alignment", "Color" and a button for each block around the cursor (a table, a list, a callout …) swap in
/// a row of buttons, "+" opens the insert menu below the block (as "/" does).
struct EditorToolbar: View, ToolbarButtons {
    private enum Mode: Hashable {
        case main, blockType, language, alignment, color, table, tableFormat
        /// The row of a block around the cursor, by its place in `DocumentModel.activeContainers`.
        case container(Int)
    }

    @Bindable var model: DocumentModel
    /// Whether the page is wide enough for columns side by side, where their layout shows (`ColumnsNodeView`).
    let sideBySide: Bool
    @State private var mode: Mode = .main
    @State private var confirmsDelete = false
    @State private var confirmsTableDelete = false
    @State private var confirmsContainerDelete = false
    /// What the table format row's colors, alignments and "Clear" change.
    @State private var formatScope = DocumentModel.TableScope.cell

    private var isCode: Bool { model.active?.type == "codeBlock" }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    switch mode {
                    case .main: mainRow
                    case .blockType: blockTypeRow
                    case .language: languageRow
                    case .alignment: alignmentRow
                    case .color: colorRow
                    case .table: tableRow
                    case .tableFormat: tableFormatRow
                    case .container(let index): containerRow(index)
                    }
                }
                .padding(.horizontal, 4)
            }
            // Each row starts at its beginning ("Back" first), not where the last one was scrolled to.
            .id(mode)
            // The set's `keyboard-hide` points up, as if it brought the keyboard back.
            iconButton("Done", .Tabler.keyboardShow, id: "editor-done") { model.deactivate() }
                .padding(.leading, 6)
        }
        // The table rows stay while the cursor goes from cell to cell, as their actions move it to new rows and columns.
        .onChange(of: model.active) { _, _ in
            if case .container = mode { mode = .main }
            if mode == .blockType || mode == .language || mode == .color || model.activeTablePosition == nil { mode = .main }
        }
    }

    // MARK: - Rows

    @ViewBuilder
    private var mainRow: some View {
        // A toggle title or footnote text can't change type or be copied alone (see `conversionTemplates`).
        let isFixedPart = model.conversionTemplates.isEmpty
        let inFootnote = model.active.map { model.insertLocation(of: $0) } == .footnote
        if !isFixedPart {
            modeButton(Text(currentTypeTitle), "Block type", id: "editor-block-type") { mode = .blockType }
        }
        if isCode {
            modeButton(Text(verbatim: codeLanguage), "Language", id: "editor-language") { mode = .language }
        }
        // The blocks around the cursor, each with its own actions.
        ForEach(Array(model.activeContainers.enumerated()), id: \.offset) { index, ref in
            let container = BlockContainer(ref.type)
            iconButton(container.title, container.icon, id: "editor-\(container.id)") {
                mode = ref.type == "table" ? .table : .container(index)
            }
        }
        iconButton("Insert block", .Tabler.plus, id: "editor-insert", active: model.showsPlusMenu) { model.togglePlusMenu() }
        // In a list item, as Shift-Tab and Tab on the web: the item one level out or in.
        if model.isInListItem {
            let levels = model.activeItemLevels
            iconButton("Outdent", .Tabler.indentDecrease, id: "editor-outdent") { Task { await model.moveActiveItemLevel(inward: false) } }
                .disabled(levels?.outdent != true)
            iconButton("Indent", .Tabler.indentIncrease, id: "editor-indent") { Task { await model.moveActiveItemLevel(inward: true) } }
                .disabled(levels?.indent != true)
        }
        divider
        Group {
            iconButton("Bold", .Tabler.bold, id: "format-bold", active: hasIntent(.stronglyEmphasized)) { toggleIntent(.stronglyEmphasized) }
            iconButton("Italic", .Tabler.italic, id: "format-italic", active: hasIntent(.emphasized)) { toggleIntent(.emphasized) }
            iconButton("Underline", .Tabler.underline, id: "format-underline", active: isUnderlined) { toggleUnderline() }
            iconButton("Strikethrough", .Tabler.strikethrough, id: "format-strike", active: isStruck) { toggleStrikethrough() }
            // Inline code sits with the formats, as on the web.
            iconButton("Inline code", .Tabler.code, id: "format-code", active: isCodeFormatted) { toggleCode() }
        }
        .disabled(isCode)
        // Like "/code"; footnotes hold only paragraphs, so they don't offer it.
        if !inFootnote {
            iconButton("Code block", .Tabler.braces, id: "editor-code-block", active: isCode) { toggleCodeBlock() }
        }
        Group {
            iconButton("Highlight", .Tabler.highlight, id: "format-highlight", active: isHighlighted) { toggleHighlight() }
            iconButton("Color", .Tabler.palette, id: "format-color", active: hasTextColor) { mode = .color }
            iconButton("Link", .Tabler.link, id: "format-link", active: isActive { $0.link != nil }) { model.editsLink = true }
                .disabled(model.selectsOnlyCode)
            iconButton("Line break", .Tabler.cornerDownLeft, id: "format-linebreak") { model.insertLineBreak() }
        }
        .disabled(isCode)
        // After the formats, which are used more and stay on the first screen of an iPhone's toolbar.
        if !model.isInListItem, let steps = model.activeIndentSteps {
            // In a paragraph or heading, as Shift-Tab and Tab on the web (Docmost's Indent): a step out or in.
            iconButton("Outdent", .Tabler.indentDecrease, id: "editor-block-outdent") { Task { await model.indentActive(inward: false) } }
                .disabled(!steps.outdent)
            iconButton("Indent", .Tabler.indentIncrease, id: "editor-block-indent") { Task { await model.indentActive(inward: true) } }
                .disabled(!steps.indent)
        }
        if model.alignsActiveBlock {
            iconButton("Alignment", model.activeAlignment.icon, id: "editor-alignment") { mode = .alignment }
                .accessibilityValue(Text(model.activeAlignment.title))
        }
        // Like "Comment" in the selection menu.
        if model.canComment {
            iconButton("Comment", .Tabler.message, id: "format-comment") { model.editsComment = true }
                .disabled(!model.canCommentOnSelection)
        }
        divider
        iconButton("Undo", .Tabler.arrowBackUp, id: "editor-undo") { Task { await model.undo() } }
        iconButton("Redo", .Tabler.arrowForwardUp, id: "editor-redo") { Task { await model.redo() } }
        divider
        if !isFixedPart {
            iconButton("Duplicate", .Tabler.copyPlus, id: "editor-duplicate") {
                guard let ref = model.active?.ref else { return }
                Task { await model.duplicate(ref) }
            }
        }
        // The line, or the block around it where the line can't go alone: the question names it.
        let deleted = model.trashTarget
        iconButton("Delete", .Tabler.trash, id: "editor-delete") { confirmsDelete = true }
            .disabled(deleted == nil)
            // On the button: iOS shows the confirmation as a popover from the view it's attached to.
            .confirmationDialog(Text(BlockContainer.question(deleting: deleted?.type)), isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await model.trash(deleted?.type) } }
            }
    }

    @ViewBuilder
    private var blockTypeRow: some View {
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        ForEach(model.conversionTemplates) { template in
            iconButton(template.titleResource, template.icon, id: "type-\(template.rawValue)") {
                mode = .main
                model.convertActive(to: template)
            }
        }
        // Like the web's "Turn into → Synced block": the block becomes a synced block's source.
        if model.active?.ref.isTopLevel == true {
            iconButton("Synced block", .Tabler.quote, id: "type-synced-block") {
                mode = .main
                Task { await model.wrapActiveInSyncedBlock() }
            }
        }
    }

    /// The code block's language, as the web's picker in the block's header sets it; the header here shows it.
    @ViewBuilder
    private var languageRow: some View {
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        ForEach(Self.languages, id: \.self) { language in
            toolbarChoice(active: language == codeLanguage, width: nil) {
                guard let ref = model.active?.ref else { return }
                mode = .main
                Task { await model.setAttributes(of: ref, ["language": language == "plaintext" ? .null : .string(language)]) }
            } label: {
                Text(verbatim: language).font(.subheadline).padding(.horizontal, 8)
            }
            .accessibilityIdentifier("language-\(language)")
        }
    }

    private static let languages = [
        "plaintext", "swift", "javascript", "typescript", "python", "json", "bash", "shell", "html", "css", "sql",
        "yaml", "markdown", "java", "kotlin", "go", "rust", "c", "cpp", "csharp", "php", "ruby", "xml", "mermaid",
    ]

    /// The language of the code block being edited; "plaintext" without one.
    private var codeLanguage: String {
        let language = model.active?.attrs?["language"]?.stringValue ?? ""
        return language.isEmpty ? "plaintext" : language
    }

    /// As the web's alignment menu: left, center, right. Justified text shows left-aligned in the app (BACKLOG), so it isn't
    /// offered; a justified block shows none of the three as chosen.
    @ViewBuilder
    private var alignmentRow: some View {
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        alignButton(.left, "Align left")
        alignButton(.center, "Align center")
        alignButton(.right, "Align right")
    }

    private func alignButton(_ align: TextAlign, _ title: LocalizedStringResource) -> some View {
        iconButton(title, align.icon, id: "align-\(align.rawValue)", active: model.activeAlignment == align) {
            mode = .main
            Task { await model.alignActive(align) }
        }
    }

    /// As the web's color menu: its text colors, then its highlights, each with "Default" taking the color away. Like the
    /// format buttons, a color applies to the selection, or to what is typed next.
    @ViewBuilder
    private var colorRow: some View {
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        textColorButton(nil)
        ForEach(EditorText.textColors, id: \.name) { textColorButton((key: $0.name, value: $0.hex)) }
        divider
        highlightButton(nil)
        ForEach(HighlightColors.names, id: \.self) { highlightButton($0) }
    }

    private func textColorButton(_ color: (key: String, value: String)?) -> some View {
        let shown = color.flatMap { Color(hex: $0.value) }
        return textColorButton(color, active: shown.map { shown in isActive { $0.foregroundColor == shown } } ?? false) {
            EditorText.transformRuns(of: &model.activeText, in: &model.activeSelection) { EditorText.setTextColor(color?.value, in: &$0) }
            mode = .main
        }
    }

    private func highlightButton(_ name: String?) -> some View {
        // Also a highlight stored by its hex alone, which shows in a color of its own.
        let active = name.map { name in
            isActive { $0.backgroundColor == EditorText.highlightColor(name) || $0.docmost.highlight?.lowercased() == HighlightColors.hex(for: name) }
        } ?? false
        return highlightButton(name, active: active) {
            EditorText.transformRuns(of: &model.activeText, in: &model.activeSelection) { EditorText.setHighlight(named: name, in: &$0) }
            mode = .main
        }
    }

    /// The table's actions on the cell being edited, as in the web's table menus. Merging goes cell by cell (the app
    /// has no cell selection); colors, alignment and "Clear" have a row of their own.
    @ViewBuilder
    private var tableRow: some View {
        let table = model.activeTableState ?? DocumentModel.TableState()
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        tableButton("Add row above", .Tabler.rowInsertTop, id: "table-insert-row-above", .insertRowAbove)
        tableButton("Add row below", .Tabler.rowInsertBottom, id: "table-insert-row-below", .insertRowBelow)
        tableButton("Add column left", .Tabler.columnInsertLeft, id: "table-insert-column-left", .insertColumnLeft)
        tableButton("Add column right", .Tabler.columnInsertRight, id: "table-insert-column-right", .insertColumnRight)
        divider
        iconButton("Color and alignment", .Tabler.palette, id: "table-format") {
            formatScope = .cell
            mode = .tableFormat
        }
        divider
        tableButton("Header row", .Tabler.tableRow, id: "table-header-row", .toggleHeaderRow, active: table.headerRow)
        tableButton("Header column", .Tabler.tableColumn, id: "table-header-column", .toggleHeaderColumn,
                    active: table.headerColumn)
        tableButton("Header cell", .Tabler.boxAlignTopLeft, id: "table-header-cell", .toggleHeaderCell, active: table.headerCell)
        divider
        tableButton("Merge with the cell to the right", .Tabler.viewportNarrow, id: "table-merge-right", .mergeRight)
            .disabled(!table.canMergeRight)
        tableButton("Merge with the cell below", .Tabler.viewportShort, id: "table-merge-down", .mergeDown)
            .disabled(!table.canMergeDown)
        tableButton("Split cell", .Tabler.squareToggle, id: "table-split", .split)
            .disabled(!table.canSplit)
        divider
        tableButton("Move row up", .Tabler.arrowUp, id: "table-move-row-up", .moveRowUp)
            .disabled(!table.canMoveRowUp)
        tableButton("Move row down", .Tabler.arrowDown, id: "table-move-row-down", .moveRowDown)
            .disabled(!table.canMoveRowDown)
        tableButton("Move column left", .Tabler.arrowLeft, id: "table-move-column-left", .moveColumnLeft)
            .disabled(!table.canMoveColumnLeft)
        tableButton("Move column right", .Tabler.arrowRight, id: "table-move-column-right", .moveColumnRight)
            .disabled(!table.canMoveColumnRight)
        tableButton("Sort A → Z", .Tabler.sortAscendingLetters, id: "table-sort-ascending", .sort(descending: false))
            .disabled(!table.canSort)
        tableButton("Sort Z → A", .Tabler.sortDescendingLetters, id: "table-sort-descending", .sort(descending: true))
            .disabled(!table.canSort)
        divider
        iconButton("Duplicate table", .Tabler.copyPlus, id: "table-duplicate") {
            guard let path = model.activeTablePosition?.tablePath, let table = model.node(at: path) else { return }
            Task { await model.duplicate(NodeRef(path: path, node: table)) }
        }
        divider
        tableButton("Delete row", .Tabler.rowRemove, id: "table-delete-row", .deleteRow)
        tableButton("Delete column", .Tabler.columnRemove, id: "table-delete-column", .deleteColumn)
        iconButton("Delete table", .Tabler.trashX, id: "table-delete") { confirmsTableDelete = true }
            .confirmationDialog("Delete this table?", isPresented: $confirmsTableDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await model.editTable(.deleteTable) } }
            }
    }

    /// Colors, alignment and "Clear" for the cell, its row or its column.
    @ViewBuilder
    private var tableFormatRow: some View {
        let table = model.activeTableState ?? DocumentModel.TableState()
        // Of the cell: its row or column can have several.
        let shows = formatScope == .cell
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .table }
        divider
        scopeButton("Cell", .cell)
        scopeButton("Row", .row)
        scopeButton("Column", .column)
        divider
        ForEach(DocumentModel.TableColor.allCases, id: \.self) { color in
            colorButton(color, active: shows && table.color == color)
        }
        divider
        tableButton("Align left", TextAlign.left.icon, id: "table-align-left", .align(.left, formatScope), active: shows && table.align == .left)
        tableButton("Align center", TextAlign.center.icon, id: "table-align-center", .align(.center, formatScope), active: shows && table.align == .center)
        tableButton("Align right", TextAlign.right.icon, id: "table-align-right", .align(.right, formatScope), active: shows && table.align == .right)
        divider
        tableButton("Clear", .Tabler.eraser, id: "table-clear", .clear(formatScope))
    }

    /// The own actions of a block around the cursor, on the whole block: the table's row has the table's.
    @ViewBuilder
    private func containerRow(_ index: Int) -> some View {
        let containers = model.activeContainers
        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
        divider
        if containers.indices.contains(index) {
            let ref = containers[index]
            let container = BlockContainer(ref.type)
            if ref.type == "callout" {
                calloutButtons(ref)
                divider
            } else if ref.type == "columns" {
                columnsButtons(ref)
                divider
            }
            iconButton(container.duplicate, .Tabler.copyPlus, id: "\(container.id)-duplicate") {
                Task { await model.duplicate(ref) }
            }
            iconButton(container.delete, .Tabler.trash, id: "\(container.id)-delete") { confirmsContainerDelete = true }
                // On the button: iOS shows the confirmation as a popover from the view it's attached to.
                .confirmationDialog(Text(container.question), isPresented: $confirmsContainerDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) {
                        model.deactivate()
                        Task { await model.delete(ref) }
                    }
                }
        }
    }

    /// Sets the callout's emoji and switches its type, as the web's callout menu does. The emoji comes first, the web has
    /// it last.
    @ViewBuilder
    private func calloutButtons(_ ref: NodeRef) -> some View {
        let callout = model.node(at: ref.path)
        let icon = callout?.calloutIcon
        // The emoji keyboard: an emoji becomes the icon, its delete key takes the icon away (`pickCalloutIcon`).
        toolbarChoice(active: false) { model.pickCalloutIcon(path: ref.path) } label: {
            if let icon { Text(verbatim: icon) } else { EditorIcon(.Tabler.moodSmile) }
        }
        .accessibilityLabel("Emoji")
        .accessibilityValue(icon ?? "")
        .accessibilityIdentifier("callout-icon")
        // The web's types. "Default", which it doesn't offer, has the symbol of "Info"; such a callout shows none as chosen.
        ForEach(CalloutKind.allCases.filter { $0 != .default }, id: \.self) { kind in
            toolbarChoice(active: kind == callout?.calloutKind, isColored: true) {
                Task { await model.setAttributes(of: ref, ["type": .string(kind.rawValue)]) }
            } label: {
                EditorIcon(kind.icon).foregroundStyle(kind.tint)
            }
            .accessibilityLabel(Text(kind.title))
            .accessibilityIdentifier("callout-\(kind.rawValue)")
        }
    }

    /// The number of columns and, side by side, their layout, as in the web's columns menu.
    @ViewBuilder
    private func columnsButtons(_ ref: NodeRef) -> some View {
        let columns = model.node(at: ref.path)
        let count = columns?.children.count ?? 0
        ForEach(2...5, id: \.self) { number in
            toolbarChoice(active: number == count) { Task { await model.setColumnCount(number, at: ref.path) } } label: {
                Text("\(number)").fontWeight(.semibold)
            }
            .accessibilityLabel(Text("\(number) Columns"))
            .accessibilityIdentifier("columns-count-\(number)")
        }
        let presets = sideBySide ? Self.columnPresets(count) : []
        if !presets.isEmpty {
            divider
            let layout = columns?.string("layout") ?? ""
            ForEach(presets, id: \.layout) { preset in
                iconButton(preset.title, preset.icon, id: "columns-\(preset.layout)",
                           active: preset.layout == layout || (layout.isEmpty && preset.layout.hasSuffix("_equal"))) {
                    Task { await model.setAttributes(of: ref, ["layout": .string(preset.layout)]) }
                }
            }
        }
    }

    /// The web's layouts, which only two and three columns have.
    private static func columnPresets(_ count: Int) -> [(layout: String, title: LocalizedStringResource, icon: ImageResource)] {
        switch count {
        case 2:
            [("two_equal", "Equal columns", .Tabler.columns2), ("two_left_sidebar", "Left sidebar", .Tabler.layoutSidebar),
             ("two_right_sidebar", "Right sidebar", .Tabler.layoutSidebarRight)]
        case 3:
            [("three_equal", "Equal columns", .Tabler.columns3), ("three_with_sidebars", "Wide center", .Tabler.layoutAlignCenter),
             ("three_left_wide", "Left wide", .Tabler.layoutSidebarRight), ("three_right_wide", "Right wide", .Tabler.layoutSidebar)]
        default: []
        }
    }

    private func tableButton(_ title: LocalizedStringResource, _ icon: ImageResource, id: String, _ edit: DocumentModel.TableEdit,
                             active: Bool = false) -> some View {
        iconButton(title, icon, id: id, active: active) { Task { await model.editTable(edit) } }
    }

    private func scopeButton(_ title: LocalizedStringResource, _ scope: DocumentModel.TableScope) -> some View {
        toolbarChoice(active: formatScope == scope) { formatScope = scope } label: {
            TableScopeIcon(scope: scope)
        }
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("table-scope-\(scope.rawValue)")
    }

    /// A swatch in the color the cell shows (`TableCellView.background`).
    private func colorButton(_ color: DocumentModel.TableColor, active: Bool) -> some View {
        toolbarChoice(active: active) { Task { await model.editTable(.background(color, formatScope)) } } label: {
            if color == .none {
                EditorIcon(.Tabler.ban)
            } else {
                Circle()
                    .fill(HighlightPalette.color(name: color.name, hex: color.hex))
                    .overlay(Circle().strokeBorder(.themeLine))
                    .frame(width: 20, height: 20)
            }
        }
        .accessibilityLabel(Text(color.title))
        .accessibilityIdentifier("table-color-\(color.rawValue)")
    }

    // MARK: - Block type

    private var currentTypeTitle: LocalizedStringKey {
        switch model.active?.type {
        case "heading":
            switch model.active?.attrs?["level"]?.intValue ?? 1 {
            case 1: return "H1"
            case 2: return "H2"
            default: return "H3"
            }
        case "codeBlock": return "Code"
        default:
            if model.active?.itemPath != nil { return "List" }
            return "Text"
        }
    }

    // MARK: - Formats

    private func isActive(_ check: (AttributeContainer) -> Bool) -> Bool { model.activeTextHas(check) }

    private func hasIntent(_ intent: InlinePresentationIntent) -> Bool { model.activeTextHasIntent(intent) }
    private func toggleIntent(_ intent: InlinePresentationIntent) { model.toggleIntent(intent) }

    // Underline, strikethrough, code and highlight also set SwiftUI attributes that survive typing (`EditorText`), both
    // sides together. Underline and strikethrough count only the visible style, like saving (`EditorText.normalized`).

    private var isUnderlined: Bool { isActive { $0.underlineStyle != nil } }
    private var isStruck: Bool { model.activeTextIsStruck }
    private var isCodeFormatted: Bool { model.activeTextIsCode }
    /// A text color across the selection (or for what is typed next): a stored one, or one of the web's typed text shows.
    private var hasTextColor: Bool {
        isActive { attributes in
            attributes.docmost.inlineNode == nil
                && (attributes.docmost.textColor != nil || EditorText.textColors.contains { $0.color == attributes.foregroundColor })
        }
    }
    private var isHighlighted: Bool { model.activeTextIsHighlighted }

    private func toggleUnderline() {
        let enabled = isUnderlined
        EditorText.transformRuns(of: &model.activeText, in: &model.activeSelection) { container in
            if !enabled, EditorText.isCode(container) { return }
            container.docmost.underline = enabled ? nil : true
            container.underlineStyle = enabled ? nil : .single
        }
    }

    private func toggleStrikethrough() { model.toggleStrikethrough() }

    /// Like "/code": block to code block (keeping its text), code block back to paragraph. Where the line can't become
    /// one (an item's first line, a toggle's title, …), inserts one after the enclosing block.
    private func toggleCodeBlock() {
        guard let active = model.active else { return }
        if active.type == "codeBlock" {
            Task { await model.convert(active.ref, to: .paragraph) }
        } else if model.conversionTemplates.contains(.codeBlock) {
            Task { await model.convert(active.ref, to: .codeBlock) }
        } else {
            Task { await model.insertTemplate(.codeBlock, placement: .afterTopLevel(active.ref)) }
        }
    }

    private func toggleCode() { model.toggleInlineCode() }

    private func toggleHighlight() { model.toggleHighlight() }
}

/// The keyboard's bar in the theme's color, instead of the plain glass iOS gives a keyboard's toolbar.
struct KeyboardBar: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 6)
            .frame(height: 48)
            .background(.themeBar, in: .capsule)
            .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// iOS greys a disabled button's label only where the label has no style of its own.
private struct DimsWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View { content.opacity(isEnabled ? 1 : 0.35) }
}

/// What the keyboard's bars are made of: the one for the block being edited and the one for several (`SelectionToolbar`).
private protocol ToolbarButtons: View {}

private extension ToolbarButtons {
    var divider: some View {
        Divider().frame(height: 20)
    }

    func iconButton(_ title: LocalizedStringResource, _ icon: ImageResource, id: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        toolbarChoice(active: active, action: action) { EditorIcon(icon) }
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier(id)
    }

    /// The toolbar's button, square unless `width` is nil (as wide as its label), tinted while what it stands for applies
    /// (a format, a color, a scope). One place, so that every button shows it, and tells VoiceOver it's selected, the same
    /// way. A label with a color of its own (`isColored`) gets the pale tint, on which that color shows.
    func toolbarChoice<Label: View>(active: Bool, width: CGFloat? = 30, isColored: Bool = false, action: @escaping () -> Void,
                                            @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label()
                .frame(width: width, height: 30)
                .foregroundStyle(active && !isColored ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.themeInk))
                .background(active ? Color.accentColor.opacity(isColored ? 0.18 : 1) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .modifier(DimsWhenDisabled())
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Opens the row that sets `value` (the block's type, a code block's language), which it shows.
    func modeButton(_ value: Text, _ title: LocalizedStringResource, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                value.font(.subheadline.weight(.semibold))
                EditorIcon(.Tabler.chevronDown, size: 14)
            }
            .padding(.horizontal, 8)
            .frame(height: 30)
            .foregroundStyle(.themeInk)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(title))
        // What the button shows: the label alone told VoiceOver nothing of the block's type.
        .accessibilityValue(value)
        .accessibilityIdentifier(id)
    }

    /// "A" in the color (`name`/`hex` of `TextColors`), as the web's swatches; none for "Default".
    func textColorButton(_ color: (key: String, value: String)?, active: Bool, action: @escaping () -> Void) -> some View {
        toolbarChoice(active: active, isColored: true, action: action) {
            Text(verbatim: "A")
                .font(.body.weight(.semibold))
                .foregroundStyle(color.flatMap { Color(hex: $0.value) } ?? Color.primary)
        }
        .accessibilityLabel(Text(EditorText.colorTitle(color?.key)))
        .accessibilityHint(Text("Text color"))
        .accessibilityIdentifier("text-color-\(color?.key ?? "default")")
    }

    /// A swatch in the highlight's color (`HighlightColors`); none for "Default".
    func highlightButton(_ name: String?, active: Bool, action: @escaping () -> Void) -> some View {
        toolbarChoice(active: active, action: action) {
            if let name {
                Circle()
                    .fill(EditorText.highlightColor(name))
                    .overlay(Circle().strokeBorder(.themeLine))
                    .frame(width: 20, height: 20)
            } else {
                EditorIcon(.Tabler.ban)
            }
        }
        .accessibilityLabel(Text(EditorText.colorTitle(name)))
        .accessibilityHint(Text("Highlight color"))
        .accessibilityIdentifier("highlight-color-\(name ?? "default")")
    }
}

/// The keyboard's bar while a selection runs over several blocks (`PageSelectionView`), which shows it as its accessory:
/// what the web's menu at such a selection offers, with the buttons of `EditorToolbar`.
struct SelectionToolbar: View, ToolbarButtons {
    private enum Mode { case main, blockType, alignment, color }

    let model: DocumentModel
    @State private var mode = Mode.main

    var body: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    if mode == .main {
                        mainRow
                    } else {
                        iconButton("Back", .Tabler.chevronLeft, id: "editor-back") { mode = .main }
                        divider
                    }
                    switch mode {
                    case .main: EmptyView()
                    case .blockType: blockTypeRow
                    case .alignment: alignmentRow
                    case .color: colorRow
                    }
                }
                .padding(.horizontal, 4)
            }
            .id(mode)
            iconButton("Done", .Tabler.keyboardShow, id: "editor-done") { model.deselectBlock() }
                .padding(.leading, 6)
        }
        // As iOS shows `EditorToolbar`: the bar stays where it was as the selection leaves the block being edited.
        .tint(.primary)
        .modifier(KeyboardBar())
        .padding(.horizontal, 16)
        // Hosted by UIKit, it doesn't get it from the root view.
        .themeAccent()
        .onChange(of: model.selectsBlocks) { mode = .main }
    }

    private var kinds: [String] { model.selectionState?.kinds ?? [] }

    @ViewBuilder
    private var mainRow: some View {
        if !kinds.isEmpty {
            modeButton(Text("Turn into"), "Block type", id: "editor-block-type") { mode = .blockType }
            divider
        }
        markButton("Bold", .Tabler.bold, id: "format-bold", "bold")
        markButton("Italic", .Tabler.italic, id: "format-italic", "italic")
        markButton("Underline", .Tabler.underline, id: "format-underline", "underline")
        markButton("Strikethrough", .Tabler.strikethrough, id: "format-strike", "strike")
        markButton("Inline code", .Tabler.code, id: "format-code", "code")
        iconButton("Highlight", .Tabler.highlight, id: "format-highlight", active: model.selectionHas("highlight")) {
            model.formatSelection(.highlight(model.selectionHas("highlight") ? nil : "yellow"))
        }
        iconButton("Color", .Tabler.palette, id: "format-color", active: model.selectionHas("textStyle")) { mode = .color }
        iconButton("Link", .Tabler.link, id: "format-link", active: model.selectionHas("link")) { model.editsLink = true }
        iconButton("Alignment", (model.selectionState?.align.flatMap(TextAlign.init) ?? .left).icon, id: "editor-alignment") { mode = .alignment }
        if model.canComment {
            iconButton("Comment", .Tabler.message, id: "format-comment") { model.editsComment = true }
        }
        divider
        iconButton("Undo", .Tabler.arrowBackUp, id: "editor-undo") { model.stepHistoryInSelection(redo: false) }
        iconButton("Redo", .Tabler.arrowForwardUp, id: "editor-redo") { model.stepHistoryInSelection(redo: true) }
        divider
        iconButton("Delete", .Tabler.trash, id: "editor-delete") { model.replaceSelection(typing: .delete) }
    }

    private func markButton(_ title: LocalizedStringResource, _ icon: ImageResource, id: String, _ mark: String) -> some View {
        iconButton(title, icon, id: id, active: model.selectionHas(mark)) { model.formatSelection(.toggleMark(mark)) }
    }

    @ViewBuilder
    private var blockTypeRow: some View {
        ForEach(BlockTemplate.allCases.filter { kinds.contains($0.rawValue) }) { template in
            iconButton(template.titleResource, template.icon, id: "type-\(template.rawValue)") { format(.convert(template.rawValue)) }
        }
        if kinds.contains("syncedBlock") {
            iconButton("Synced block", .Tabler.quote, id: "type-synced-block") { format(.convert("syncedBlock")) }
        }
    }

    @ViewBuilder
    private var alignmentRow: some View {
        alignButton(.left, "Align left")
        alignButton(.center, "Align center")
        alignButton(.right, "Align right")
    }

    private func alignButton(_ align: TextAlign, _ title: LocalizedStringResource) -> some View {
        iconButton(title, align.icon, id: "align-\(align.rawValue)", active: model.selectionState?.align == align.rawValue) { format(.align(align.rawValue)) }
    }

    @ViewBuilder
    private var colorRow: some View {
        let marks = model.selectionState?.marks ?? []
        textColorButton(nil, active: false) { format(.setMark("textStyle", attrs: nil)) }
        ForEach(EditorText.textColors, id: \.name) { color in
            let isSet = marks.contains { $0.type == "textStyle" && $0.string("color")?.lowercased() == color.hex.lowercased() }
            textColorButton((key: color.name, value: color.hex), active: isSet) { format(.set(.textColor(color.hex))) }
        }
        divider
        highlightButton(nil, active: false) { format(.highlight(nil)) }
        ForEach(HighlightColors.names, id: \.self) { name in
            let isSet = marks.contains { $0.type == "highlight" && $0.string("color")?.lowercased() == HighlightColors.hex(for: name) }
            highlightButton(name, active: isSet) { format(.highlight(name)) }
        }
    }

    private func format(_ edit: RangeEdit) {
        mode = .main
        model.formatSelection(edit)
    }
}

/// A 3 × 3 grid with the scope's part filled: the middle cell, row or column.
private struct TableScopeIcon: View {
    let scope: DocumentModel.TableScope

    var body: some View {
        Canvas { context, size in
            let gap: CGFloat = 1.5
            let side = (min(size.width, size.height) - 2 * gap) / 3
            for row in 0..<3 {
                for column in 0..<3 {
                    let rect = CGRect(x: CGFloat(column) * (side + gap), y: CGFloat(row) * (side + gap), width: side, height: side)
                    let path = Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 1)
                    let filled = switch scope {
                    case .cell: row == 1 && column == 1
                    case .row: row == 1
                    case .column: column == 1
                    }
                    if filled {
                        context.fill(path, with: .foreground)
                    } else {
                        context.stroke(path, with: .foreground, lineWidth: 1)
                    }
                }
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// Adds, edits or removes a link: on the selection, on the link under the cursor, or as new text.
struct LinkSheet: View {
    @Bindable var model: DocumentModel
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var pageQuery = ""
    @State private var pages: [MentionSuggestion] = []
    /// Captured on open: once the address field has focus, the editor no longer has it.
    @State private var target: Target?
    @State private var isRefused = false

    /// Range the link applies to: the selection or the whole link under the cursor.
    static func target(
        in text: AttributedString, selection: AttributedTextSelection
    ) -> (range: Range<AttributedString.Index>?, insertionPoint: AttributedString.Index?) {
        switch selection.indices(in: text) {
        case .ranges(let ranges):
            return (ranges.ranges.first.map { $0.lowerBound..<(ranges.ranges.last?.upperBound ?? $0.upperBound) }, nil)
        case .insertionPoint(let index):
            // Runs by link only: a link whose text is partly bold or highlighted is several attribute runs.
            let link = text.runs[\.link].first { url, range in
                url != nil && (range.contains(index) || range.upperBound == index)
            }
            return (link?.1, index)
        }
    }

    /// What the sheet links (`target(in:selection:)`), in characters of the block's text it opened on, as the comment
    /// sheet keeps its passage. Indices of that text don't fit another: a Return or Backspace still on its way to the
    /// engine makes another block active while the sheet is open, and Apply then inserted past the new text's end (a
    /// crash) or linked other text.
    struct Target {
        /// The block (`NodeRef.identity`) and its text.
        let block: String
        let characters: String
        let range: Range<Int>?
        let insertionPoint: Int?

        init?(block: String?, text: AttributedString, selection: AttributedTextSelection) {
            guard let block else { return nil }
            let (range, insertionPoint) = LinkSheet.target(in: text, selection: selection)
            let offset = { text.characters.distance(from: text.startIndex, to: $0) }
            self.block = block
            characters = String(text.characters)
            self.range = range.map { offset($0.lowerBound)..<offset($0.upperBound) }
            self.insertionPoint = insertionPoint.map(offset)
        }

        /// The target's indices in `text`, the active text of `block`: nil once another block is active or its text
        /// changed. A format change keeps it.
        func indices(
            in text: AttributedString, of block: String?
        ) -> (range: Range<AttributedString.Index>?, insertionPoint: AttributedString.Index?)? {
            guard block == self.block, String(text.characters) == characters else { return nil }
            let index = { text.characters.index(text.startIndex, offsetBy: $0) }
            return (range.map { index($0.lowerBound)..<index($0.upperBound) }, insertionPoint.map(index))
        }
    }

    /// The target in the active text as it is now: nil before the sheet appeared and once that text is gone. Everything
    /// reads it, the body too: the body shows the new text before `onChange` closes the sheet.
    private var current: (range: Range<AttributedString.Index>?, insertionPoint: AttributedString.Index?)? {
        target?.indices(in: model.activeText, of: model.active?.ref.identity)
    }

    /// Another text is being edited than the one the sheet opened on: the sheet closes without a change. With none, the
    /// engine is starting again beneath the sheet, or a collaborator deleted or rewrote the line: the sheet stays.
    private var targetIsGone: Bool { target != nil && current == nil && model.active != nil }

    /// The sheet links the text of several selected blocks.
    private var linksSelection: Bool { model.selectsBlocks }

    private var existingLink: URL? {
        if linksSelection {
            return model.selectionState?.marks.first { $0.type == "link" }?.string("href").flatMap { ContentLinkRouter.normalizedLink($0) }
        }
        guard let range = current?.range else { return nil }
        // The first link in it, as on the web: the selection can begin with inline code or a mention, which has none.
        return model.activeText[range].runs.first { $0.link != nil }?.link
    }

    /// The whole link the sheet edits (a selection may cover part of it): what becomes a card or mention.
    private var wholeLink: Range<AttributedString.Index>? {
        guard let range = current?.range, let url = existingLink else { return nil }
        return model.activeText.runs[\.link].first { link, linkRange in link == url && linkRange.contains(range.lowerBound) }?.1
    }

    /// The address as it gets linked: nil while empty, with spaces, or of a kind the web doesn't link either.
    private var link: URL? {
        ContentLinkRouter.normalizedLink(address).flatMap { ContentLinkRouter.isLinkable($0) ? $0 : nil }
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("https://…", text: $address)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(apply)
                        .accessibilityIdentifier("link-address")
                } footer: {
                    if let typed = ContentLinkRouter.normalizedLink(address), !ContentLinkRouter.isLinkable(typed) {
                        Text("Only web, mail and phone addresses can be linked.")
                    } else {
                        Text(linksSelection || target?.range != nil ? "The link is applied to the selected text." : "Select text first to turn it into a link; otherwise the address is inserted as text.")
                    }
                }
                Section("Link to a page") {
                    TextField("Search pages", text: $pageQuery)
                        .autocorrectionDisabled()
                    ForEach(pages) { page in
                        Button {
                            if let slugId = page.slugId, let server = session.server?.url {
                                address = ContentLinkRouter.webPageURL(server: server, slugId: slugId).absoluteString
                            }
                        } label: {
                            HStack(spacing: 8) {
                                PageIconView(icon: page.icon, size: 18)
                                Text(page.title).lineLimit(1)
                                Spacer()
                                if let space = page.subtitle {
                                    Text(space).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                // Docmost 0.97: a link of an installed integration shows as a card or mention too, as on the web.
                if let range = wholeLink, let provider = model.integrationProvider(ofLinkIn: range) {
                    Section {
                        if model.canShowLinkAsCard(in: range) {
                            Button("Show as Card") { showLink(provider: provider, as: .card) }
                        }
                        Button("Show as Mention") { showLink(provider: provider, as: .mention) }
                    }
                }
                if existingLink != nil {
                    Button("Remove Link", role: .destructive) {
                        closeAfter {
                            if linksSelection {
                                model.formatSelection(.setMark("link", attrs: nil))
                            } else if let range = current?.range {
                                setLink(nil, in: range)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Link")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Apply", action: apply)
                        .disabled(link == nil)
                        .accessibilityIdentifier("link-apply")
                }
            }
            .onAppear {
                target = Target(block: model.active?.ref.identity, text: model.activeText, selection: model.activeSelection)
                if let existing = existingLink { address = existing.absoluteString }
            }
            // Another block became active: a Return or Backspace was still on its way to the engine when the sheet
            // opened.
            .onChange(of: targetIsGone) { _, gone in
                if gone { dismiss() }
            }
            .alert("The change could not be applied.", isPresented: $isRefused) {}
            .task(id: pageQuery) {
                let query = pageQuery.trimmingCharacters(in: .whitespaces)
                guard !query.isEmpty, let suggest = model.dependencies.suggest else {
                    pages = []
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if let result = try? await suggest(query) {
                    pages = MentionSuggestion.from(result).filter { $0.kind == .page }
                }
            }
        }
        .partSheet()
    }

    /// Closes the sheet after `write`, or keeps it open with the address and says so while the text can't take it, as
    /// `EditorSheetView` does.
    private func closeAfter(_ write: () -> Void) {
        guard model.isEditable, linksSelection || current != nil else {
            isRefused = true
            return
        }
        write()
        dismiss()
    }

    /// With the link as it is when tapped: the button holds the range of the body that drew it.
    private func showLink(provider: String, as display: DocumentModel.IntegrationDisplay) {
        closeAfter { if let range = wholeLink { model.showLink(in: range, provider: provider, as: display) } }
    }

    /// Keeps the selection: an attribute set on the text alone moves the cursor to its end.
    private func setLink(_ url: URL?, in range: Range<AttributedString.Index>) {
        model.activeText.transform(updating: &model.activeSelection) { $0[range].link = url }
        // The line's editor tells it too, but not yet when the line has just come back with the engine.
        model.activeTextChanged()
    }

    private func apply() {
        guard let url = link else { return }
        closeAfter {
            if linksSelection {
                model.formatSelection(.set(.link(href: url.absoluteString, integrationProvider: nil)))
            } else if let range = current?.range {
                setLink(url, in: range)
            } else {
                var run = AttributedString(url.absoluteString)
                run.link = url
                let index = current?.insertionPoint ?? model.activeText.endIndex
                model.activeText.transform(updating: &model.activeSelection) { text in
                    text.insert(run, at: index)
                }
                model.activeTextChanged()
            }
        }
    }
}

extension TextAlign {
    /// The toolbar's symbol; "Alignment" shows the block's own, justified included.
    var icon: ImageResource {
        switch self {
        case .left: .Tabler.alignLeft
        case .center: .Tabler.alignCenter
        case .right: .Tabler.alignRight
        case .justify: .Tabler.alignJustified
        }
    }

    /// What VoiceOver reads as the value of "Alignment".
    var title: LocalizedStringResource {
        switch self {
        case .left: "Left"
        case .center: "Center"
        case .right: "Right"
        case .justify: "Justified"
        }
    }
}
