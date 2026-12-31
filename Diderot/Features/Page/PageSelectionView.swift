import SwiftUI
import UIKit
import DocmostKit

/// A line of a block's text as the page draws it, in `DocumentModel.documentSpace`.
struct ShownLine: Equatable {
    /// Where a character begins, `offset` UTF-16 units into the block's text.
    struct Stop: Equatable {
        let offset: Int
        let x: CGFloat
    }

    let frame: CGRect
    /// The offset the line begins at. An empty line has no stops.
    let start: Int
    let stops: [Stop]
    let isRightToLeft: Bool

    /// The place of a character, or the line's end past its last one.
    func x(at offset: Int) -> CGFloat { stops.first { $0.offset >= offset }?.x ?? (isRightToLeft ? frame.minX : frame.maxX) }

    /// SwiftUI counts a line's characters from the last line break on (a code block's lines, Shift-Return in a paragraph):
    /// the lines with offsets into the whole `text`.
    static func counted(_ lines: [ShownLine], in text: String) -> [ShownLine] {
        let starts = [0] + text.utf16.enumerated().filter { $0.element == 10 }.map { $0.offset + 1 }
        var paragraph = 0, last: Int?
        return lines.enumerated().map { index, line in
            let begins = line.stops.isEmpty || last.map { line.start <= $0 } ?? true
            if index > 0, begins { paragraph += 1 }
            last = line.stops.last?.offset
            let start = starts[min(paragraph, starts.count - 1)]
            return ShownLine(frame: line.frame, start: start + line.start, stops: line.stops.map { Stop(offset: start + $0.offset, x: $0.x) },
                             isRightToLeft: line.isRightToLeft)
        }
    }
}

/// Says where the lines of a block's text lie while a selection runs over several blocks (`PageSelectionView`).
struct ReportsLines: ViewModifier {
    let model: DocumentModel
    let path: [Int]

    private struct Report: Equatable {
        let path: [Int]
        let lines: [ShownLine]
    }

    func body(content: Content) -> some View {
        if model.selectsBlocks {
            content.backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                GeometryReader { proxy in
                    Color.clear.onChange(of: Report(path: path, lines: Self.lines(layouts, in: proxy)), initial: true) { _, report in
                        model.selectionView?.shows(report.lines, at: report.path)
                    }
                }
            }
        } else {
            content
        }
    }

    private static func lines(_ layouts: [Text.LayoutKey.AnchoredLayout], in proxy: GeometryProxy) -> [ShownLine] {
        guard let anchored = layouts.first else { return [] }
        let page = proxy.frame(in: .named(DocumentModel.documentSpace)), text = proxy[anchored.origin]
        let origin = CGPoint(x: page.minX + text.x, y: page.minY + text.y)
        // Offsets are told only as distances: the text's first character is its smallest.
        let first = anchored.layout.lazy.flatMap { $0 }.flatMap { $0 }.flatMap(\.characterIndices).min()
        return anchored.layout.map { line in
            let isRightToLeft = line.first?.layoutDirection == .rightToLeft
            let stops = line.flatMap { run -> [ShownLine.Stop] in
                run.flatMap { slice in
                    let frame = slice.typographicBounds.rect
                    return slice.characterIndices.map { index in
                        ShownLine.Stop(offset: first?.distance(to: index) ?? 0, x: origin.x + (run.layoutDirection == .rightToLeft ? frame.maxX : frame.minX))
                    }
                }
            }.sorted { $0.offset < $1.offset }
            return ShownLine(frame: line.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y), start: stops.first?.offset ?? 0, stops: stops,
                             isRightToLeft: isRightToLeft)
        }
    }
}

/// `PageSelectionView` over the page's document. Without a selection it isn't there for taps and VoiceOver: of the page's
/// size, it would lie over all of it.
struct PageSelectionLayer: View {
    let model: DocumentModel

    var body: some View {
        // VoiceOver selects whole blocks, by activating them (`BlockRangeBar`).
        let selects = model.selectsBlocks && !model.selectsWholeBlocks
        PageSelectionOverlay(model: model)
            // Another model for the page (loaded anew) gets a view of its own, which it knows.
            .id(ObjectIdentifier(model))
            .allowsHitTesting(selects)
            .accessibilityHidden(!selects)
    }
}

private struct PageSelectionOverlay: UIViewRepresentable {
    let model: DocumentModel
    @Environment(\.linkPreviews) private var linkPreviews

    func makeUIView(context: Context) -> PageSelectionView {
        let view = PageSelectionView(model: model)
        model.selectionView = view
        return view
    }

    func updateUIView(_ view: PageSelectionView, context: Context) {
        view.previewTitle = { [linkPreviews] in linkPreviews?.preview(for: $0)?.title }
        // After a sheet the selection goes on.
        if model.selectsBlocks, !model.hasActiveBlock, !model.editsInSheet { view.retakeFocus() }
    }
}

/// A selection over several blocks, with iOS's own handles, highlight and menu: to iOS the page is one text here
/// (`SelectionText`), whose lines the blocks report (`ReportsLines`). It lies over the page and takes no touch without a
/// selection. The keyboard stays with it: what is typed takes the selection's place (`DocumentModel.replaceSelection`).
final class PageSelectionView: UIView, UITextInput, UIEditMenuInteractionDelegate {
    private weak var model: DocumentModel?
    var previewTitle: (String) -> String? = { _ in nil } {
        didSet { made = nil }
    }
    private var lines: [[Int]: [ShownLine]] = [:]
    /// The page's text for the document it was made from.
    private var made: (document: PMNode, text: SelectionText)?
    private var interaction: UITextInteraction?
    private lazy var menu = UIEditMenuInteraction(delegate: self)
    private var isSelecting = false
    /// iOS sets the selection itself: telling it so again would end its drag.
    private var isSetting = false
    private var redrawsSoon = false
    /// A word to select once its block says where it lies (`selectWord`).
    private var wordAt: CGPoint?
    private lazy var toolbar: UIHostingController<SelectionToolbar>? = model.map { model in
        let toolbar = UIHostingController(rootView: SelectionToolbar(model: model))
        toolbar.view.backgroundColor = .clear
        toolbar.view.frame = CGRect(x: 0, y: 0, width: 0, height: 48)
        toolbar.view.autoresizingMask = .flexibleWidth
        toolbar.safeAreaRegions = []
        return toolbar
    }
    private lazy var undo = EditorUndoManager { [weak self] redo in
        self?.model?.stepHistoryInSelection(redo: redo)
    }

    init(model: DocumentModel) {
        self.model = model
        super.init(frame: .zero)
        addInteraction(menu)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - The page

    /// What iOS counts in. A footnote is a text of its own (`SelectionText`).
    var text: SelectionText {
        guard let model else { return SelectionText(.init(type: "doc"), previewTitle: { _ in nil }) }
        if let made, made.document == model.document { return made.text }
        let scope = model.blockRange.flatMap { range in
            model.document.node(at: Array(range.anchor.ref.path.prefix(1)))?.type == "footnotes" ? Array(range.anchor.ref.path.prefix(2)) : nil
        }
        let text = SelectionText(model.document, scope: scope, previewTitle: previewTitle)
        made = (model.document, text)
        return text
    }

    func shows(_ shown: [ShownLine], at path: [Int]) {
        lines[path] = text.line(of: path).map { ShownLine.counted(shown, in: $0.text) } ?? shown
        if let point = wordAt, let model, model.blockRange?.anchor.ref.path == path { select(wordAt: point) }
        // Once for all the blocks that say so now.
        guard !redrawsSoon else { return }
        redrawsSoon = true
        DispatchQueue.main.async { [weak self] in
            self?.redrawsSoon = false
            self?.redraw()
        }
    }

    /// The model's selection began or ended.
    func selectionBeganOrEnded() {
        guard let model else { return }
        let selects = model.selectsBlocks && !model.selectsWholeBlocks
        guard selects != isSelecting else { return }
        isSelecting = selects
        accessibilityIdentifier = selects ? "page-selection" : nil
        if selects {
            let interaction = UITextInteraction(for: model.isEditable ? .editable : .nonEditable)
            interaction.textInput = self
            addInteraction(interaction)
            self.interaction = interaction
            // Only now, so that they are told after the editor that was there before (`keyboardShown`).
            for name in Self.keyboardEvents { NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown), name: name, object: nil) }
            // A page that is only read has no editor that did so.
            model.blockRangeDrag.attach(to: self)
        } else {
            for name in Self.keyboardEvents { NotificationCenter.default.removeObserver(self, name: name, object: nil) }
            menu.dismissMenu()
            if let interaction { removeInteraction(interaction) }
            interaction = nil
            lines = [:]
            made = nil
            wordAt = nil
            // The editor that takes over takes the keyboard from here with it still up.
            DispatchQueue.main.async { [weak self] in
                guard let self, !isSelecting, isFirstResponder, model.active == nil else { return }
                _ = resignFirstResponder()
            }
        }
    }

    /// Focus comes back once a sheet is gone; while it still goes, UIKit at times refuses.
    func retakeFocus() {
        Task { [weak self] in
            for _ in 0..<5 {
                guard let self, let model, isSelecting, !model.editsInSheet, model.active == nil, !isFirstResponder else { return }
                takeFocus()
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    /// Takes the keyboard over from the editor, which lets go of it only then.
    func takeFocus() {
        guard isSelecting, window != nil, !isFirstResponder else { return }
        _ = becomeFirstResponder()
        redraw()
    }

    private static let keyboardEvents = [UIResponder.keyboardDidShowNotification, UIResponder.keyboardDidChangeFrameNotification]

    /// The keyboard has this view's bar now. As a block is tapped, SwiftUI's editor notes to scroll the page to it once the
    /// keyboard shows; with the keyboard up it does so only now, to where the block was then. The page stays where it is.
    @objc private func keyboardShown() { superviewScrollView?.stopScrollingAndZooming() }

    /// iOS shows handles and highlight only of the selection it is told of, and only once the view that shows them is on,
    /// which it isn't by itself for a selection that nobody tapped.
    func redraw() {
        guard isSelecting else { return }
        accessibilityValue = selectedText
        if !isSetting {
            inputDelegate?.selectionWillChange(self)
            inputDelegate?.selectionDidChange(self)
        }
        guard let display = interactions.lazy.compactMap({ $0 as? UITextSelectionDisplayInteraction }).first else { return }
        display.isActivated = true
        display.setNeedsSelectionUpdate()
    }

    var selectedText: String {
        guard let range = selection else { return "" }
        return text(in: range) ?? ""
    }

    // MARK: - Reaching with a finger

    /// Moves the selection's end that follows the finger to `point`.
    func extend(to point: CGPoint) {
        guard let model, let anchor = model.blockRange?.anchor, let position = closestPosition(to: point) as? Position else { return }
        let text = text
        guard let fixed = text.position(of: anchor, after: false) else { return }
        // At the other end nothing would be selected: the last selection stays, as with iOS's own handles.
        guard position.offset != fixed else { return }
        let goesBack = position.offset < fixed
        guard let head = text.end(at: position.offset, after: !goesBack) else { return }
        model.selectBlocks(from: anchor, to: head)
        redraw()
    }

    /// Selects the word at `point` of the block the selection was just begun with, once it says where its text lies.
    func select(wordAt point: CGPoint) {
        wordAt = point
        guard let position = closestPosition(to: point), !lines.isEmpty else { return }
        wordAt = nil
        let word = tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.forward))
            ?? tokenizer.rangeEnclosingPosition(position, with: .word, inDirection: .storage(.backward))
        if let word { selectedTextRange = word }
        showMenu()
    }

    /// The menu at the selection, as iOS shows it when one of its own handles is let go.
    func showMenu() {
        // Once the handles are where the finger left them.
        DispatchQueue.main.async { [self] in
            guard isSelecting, let shown = shownSelection else { return }
            menu.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: CGPoint(x: shown.midX, y: shown.minY)))
        }
    }

    /// Where the part of the selection on the screen lies, with its handles, which the menu must not cover.
    private var shownSelection: CGRect? {
        guard let range = selection else { return nil }
        let visible = (superviewScrollView?.bounds).map { convert($0, from: superviewScrollView) } ?? bounds
        let shown = selectionRects(for: range).map(\.rect).filter { $0.intersects(visible) }
        guard let first = shown.first else { return nil }
        return shown.dropFirst().reduce(first) { $0.union($1) }.insetBy(dx: 0, dy: -14)
    }

    private var superviewScrollView: UIScrollView? {
        sequence(first: superview) { $0?.superview }.lazy.compactMap { $0 as? UIScrollView }.first
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        isSelecting && model?.active == nil && super.point(inside: point, with: event)
    }

    // MARK: - Keyboard

    override var canBecomeFirstResponder: Bool { isSelecting }
    override var inputAccessoryView: UIView? { model?.isEditable == true ? toolbar?.view : nil }
    /// A page that is only read has a selection, but no keyboard.
    override var inputView: UIView? { model?.isEditable == true ? nil : UIView() }
    override var undoManager: UndoManager? { model?.isEditable == true ? undo : super.undoManager }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        // The keyboard was swiped away: as in a block's text, that ends it. Not for a sheet or the editor.
        if resigned, isSelecting, let model, !model.editsInSheet, model.active == nil, !model.replacesSelection { model.deselectBlock() }
        return resigned
    }

    var hasText: Bool { true }
    func insertText(_ text: String) { model?.replaceSelection(typing: .text(text)) }
    func deleteBackward() { model?.replaceSelection(typing: .delete) }

    override var keyCommands: [UIKeyCommand]? {
        guard model?.isEditable == true else { return nil }
        return TextInputHooks.keyCommands + [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(end))]
    }

    @objc private func end() { model?.deselectBlock() }

    @objc(docmostEditorKey:) private func editorKey(_ command: UIKeyCommand) {
        guard let input = command.input, let key = EditorKeyAction(input: input, modifiers: command.modifierFlags) else { return }
        model?.handleKeyInSelection(key)
    }

    // MARK: - Menu

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(copy(_:)), #selector(selectAll(_:)): return isSelecting
        case #selector(paste(_:)): return isSelecting && model?.isEditable == true && UIPasteboard.general.numberOfItems > 0
        case #selector(cut(_:)), #selector(delete(_:)), #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)), #selector(toggleUnderline(_:)):
            return isSelecting && model?.isEditable == true
        case TextInputHooks.keySelector:
            guard let command = sender as? UIKeyCommand, let input = command.input else { return false }
            // The arrows stay iOS's, which leave the selection.
            return isSelecting && ![.lineUp, .lineDown].contains(EditorKeyAction(input: input, modifiers: command.modifierFlags))
        case #selector(end): return isSelecting
        default: return false
        }
    }

    override func copy(_ sender: Any?) { model?.copyBlockRange() }
    override func cut(_ sender: Any?) {
        model?.copyBlockRange()
        model?.replaceSelection(typing: .delete)
    }
    override func delete(_ sender: Any?) { model?.replaceSelection(typing: .delete) }
    /// Read now: iOS lets the app do so without asking only as the menu's or the keyboard's Paste is tapped.
    /// Blocks that can't be pasted leave the selection as it is; code takes their text.
    override func paste(_ sender: Any?) {
        if let model, let range = model.blockRange, range.start.ref != range.end.ref || range.start.ref.type != "codeBlock",
           let copied = BlockClipboard.copied, model.refusesBlocks(copied.blocks, from: copied.server) { return }
        let items = UIPasteboard.general.itemProviders
        model?.replaceSelection(typing: .action { [weak model] in model?.editorTextView?.paste(itemProviders: items) })
    }
    override func selectAll(_ sender: Any?) {
        selectedTextRange = textRange(from: beginningOfDocument, to: endOfDocument)
        redraw()
        showMenu()
    }
    override func toggleBoldface(_ sender: Any?) { model?.formatSelection(.toggleMark("bold")) }
    override func toggleItalics(_ sender: Any?) { model?.formatSelection(.toggleMark("italic")) }
    override func toggleUnderline(_ sender: Any?) { model?.formatSelection(.toggleMark("underline")) }

    func editMenu(for textRange: UITextRange, suggestedActions: [UIMenuElement]) -> UIMenu? { menu(with: suggestedActions) }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? { menu(with: suggestedActions) }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        shownSelection ?? CGRect(origin: configuration.sourcePoint, size: .zero)
    }

    /// "Comment" comes after what iOS puts first: cut, copy and paste.
    private func menu(with suggested: [UIMenuElement]) -> UIMenu {
        guard let model, model.canCommentOnBlocks else { return UIMenu(children: suggested) }
        let comment = UIAction(title: String(localized: "Comment"), image: UIImage(systemName: "text.bubble")) { [weak model] _ in model?.editsComment = true }
        return UIMenu(children: suggested.prefix(1) + [comment] + suggested.dropFirst())
    }

    // MARK: - UITextInput

    /// A place in the page's text (`SelectionText`).
    final class Position: UITextPosition {
        let offset: Int
        init(_ offset: Int) { self.offset = offset }
    }

    final class Range: UITextRange {
        let from: Int, to: Int
        init(_ a: Int, _ b: Int) {
            from = min(a, b)
            to = max(a, b)
        }
        override var start: UITextPosition { Position(from) }
        override var end: UITextPosition { Position(to) }
        override var isEmpty: Bool { from == to }
    }

    private final class SelectionRect: UITextSelectionRect {
        private let frame: CGRect, isFirst: Bool, isLast: Bool
        init(_ frame: CGRect, isFirst: Bool, isLast: Bool) {
            self.frame = frame
            self.isFirst = isFirst
            self.isLast = isLast
        }
        override var rect: CGRect { frame }
        override var writingDirection: NSWritingDirection { .natural }
        override var containsStart: Bool { isFirst }
        override var containsEnd: Bool { isLast }
        override var isVertical: Bool { false }
    }

    weak var inputDelegate: (any UITextInputDelegate)?
    lazy var tokenizer: any UITextInputTokenizer = UITextInputStringTokenizer(textInput: self)

    private var selection: Range? {
        guard isSelecting, let range = model?.blockRange else { return nil }
        let text = text
        let (first, last) = range.goesBack ? (range.head, range.anchor) : (range.anchor, range.head)
        guard let start = text.position(of: first, after: false), let end = text.position(of: last, after: true) else { return nil }
        return Range(start, end)
    }

    var selectedTextRange: UITextRange? {
        get { selection }
        set {
            guard let model else { return }
            guard let new = newValue as? Range else {
                // A tap on a page that is only read, which has no cursor to place.
                if !model.isEditable { DispatchQueue.main.async { model.deselectBlock() } }
                return
            }
            let old = selection, text = text
            guard !new.isEmpty else {
                // A tap, or an arrow key: the cursor goes there, into the block's own editor.
                // Not in the middle of iOS's own work on the selection.
                if let end = text.end(at: new.from, after: false) { DispatchQueue.main.async { model.leaveSelection(to: end) } }
                return
            }
            guard let start = text.end(at: new.from, after: false), let end = text.end(at: new.to, after: true) else { return }
            isSetting = true
            defer { isSetting = false }
            // The end that moved is the one under the finger (`BlockRangeDrag`).
            if new.from != old?.from, new.to == old?.to {
                model.selectBlocks(from: end, to: start)
            } else {
                model.selectBlocks(from: start, to: end)
            }
            redraw()
        }
    }

    // shortcut: letters composed in several steps (Japanese, Chinese, Korean) don't replace the selection: delete it first.
    // Once someone asks: compose in the block's editor after the deletion.
    var markedTextRange: UITextRange? { nil }
    var markedTextStyle: [NSAttributedString.Key: Any]?
    func setMarkedText(_ markedText: String?, selectedRange: NSRange) {}
    func unmarkText() {}

    var beginningOfDocument: UITextPosition { Position(0) }
    var endOfDocument: UITextPosition { Position(text.string.length) }

    func text(in range: UITextRange) -> String? {
        guard let range = range as? Range else { return nil }
        let string = text.string, end = min(range.to, string.length)
        return string.substring(with: NSRange(location: min(range.from, end), length: end - min(range.from, end)))
    }

    func replace(_ range: UITextRange, withText text: String) { insertText(text) }

    func textRange(from: UITextPosition, to: UITextPosition) -> UITextRange? {
        guard let from = from as? Position, let to = to as? Position else { return nil }
        return Range(from.offset, to.offset)
    }

    func position(from position: UITextPosition, offset: Int) -> UITextPosition? {
        guard let position = position as? Position else { return nil }
        let string = text.string, target = position.offset + offset
        guard (0...string.length).contains(target) else { return nil }
        // Not into a character of several units: an emoji, an accent.
        guard target > 0, target < string.length else { return Position(target) }
        let character = string.rangeOfComposedCharacterSequence(at: target)
        return Position(offset < 0 || character.location == target ? character.location : NSMaxRange(character))
    }

    func position(from position: UITextPosition, in direction: UITextLayoutDirection, offset: Int) -> UITextPosition? {
        switch direction {
        case .left: return self.position(from: position, offset: -offset)
        case .right: return self.position(from: position, offset: offset)
        case .up, .down:
            let caret = caretRect(for: position)
            guard !caret.isNull else { return nil }
            return closestPosition(to: CGPoint(x: caret.midX, y: direction == .up ? caret.minY - caret.height / 2 : caret.maxY + caret.height / 2))
        @unknown default: return nil
        }
    }

    func compare(_ position: UITextPosition, to other: UITextPosition) -> ComparisonResult {
        let first = (position as? Position)?.offset ?? 0, second = (other as? Position)?.offset ?? 0
        return first < second ? .orderedAscending : first > second ? .orderedDescending : .orderedSame
    }

    func offset(from: UITextPosition, to: UITextPosition) -> Int {
        ((to as? Position)?.offset ?? 0) - ((from as? Position)?.offset ?? 0)
    }

    func position(within range: UITextRange, farthestIn direction: UITextLayoutDirection) -> UITextPosition? {
        direction == .left || direction == .up ? range.start : range.end
    }

    func characterRange(byExtending position: UITextPosition, in direction: UITextLayoutDirection) -> UITextRange? {
        textRange(from: position, to: direction == .left || direction == .up ? beginningOfDocument : endOfDocument)
    }

    func baseWritingDirection(for position: UITextPosition, in direction: UITextStorageDirection) -> NSWritingDirection { .natural }
    func setBaseWritingDirection(_ writingDirection: NSWritingDirection, for range: UITextRange) {}

    // MARK: Places on the page

    /// Where a block without text lies; a line of text in a code block or table that scrolls sideways shows only in it.
    private func frame(of path: [Int]) -> CGRect? { model?.blockFrames[path] }

    func firstRect(for range: UITextRange) -> CGRect { selectionRects(for: range).first?.rect ?? .null }

    func caretRect(for position: UITextPosition) -> CGRect {
        guard let offset = (position as? Position)?.offset, let line = text.line(at: offset) else { return .null }
        let place = offset - line.start
        guard line.children != nil else {
            guard let frame = frame(of: line.ref.path) else { return .null }
            return CGRect(x: place == 0 ? frame.minX : frame.maxX, y: frame.minY, width: 2, height: frame.height)
        }
        guard let shown = lines[line.ref.path], let row = shown.last(where: { $0.start <= place }) ?? shown.first else { return .null }
        return CGRect(x: row.x(at: place) - 1, y: row.frame.minY, width: 2, height: row.frame.height)
    }

    /// The highlight, as the model has the selection: a table's cell it left takes the whole table with it.
    func selectionRects(for range: UITextRange) -> [UITextSelectionRect] {
        guard let range = range as? Range, let selected = model?.blockRange else { return [] }
        let text = text, isWhole = range.from == selection?.from && range.to == selection?.to
        var frames: [CGRect] = []
        if isWhole {
            for path in selected.paths.sorted(by: { $0.precedes($1) }) {
                if let line = text.line(of: path), line.children != nil {
                    let from = path == selected.start.ref.path ? selected.start.offset.map(line.shown) : nil
                    let to = path == selected.end.ref.path ? selected.end.offset.map(line.shown) : nil
                    frames += rects(in: line, from: from ?? 0, to: to ?? line.length)
                } else if let frame = frame(of: path) {
                    frames.append(frame)
                }
            }
        } else {
            for line in text.lines where line.start <= range.to && line.start + line.length >= range.from {
                frames += rects(in: line, from: max(range.from - line.start, 0), to: min(range.to - line.start, line.length))
            }
        }
        return frames.enumerated().map { SelectionRect($1, isFirst: $0 == 0, isLast: $0 == frames.count - 1) }
    }

    private func rects(in line: SelectionText.Line, from: Int, to: Int) -> [CGRect] {
        guard line.children != nil else { return from < to ? [frame(of: line.ref.path)].compactMap { $0 } : [] }
        guard let shown = lines[line.ref.path] else { return [] }
        return shown.indices.compactMap { index -> CGRect? in
            let row = shown[index], end = index + 1 < shown.count ? shown[index + 1].start : line.length
            let first = max(from, row.start), last = min(to, end)
            guard first < last || line.length == 0 || from == to && row.start <= from && (from < end || index == shown.count - 1) else { return nil }
            let edge = row.isRightToLeft ? row.frame.minX : row.frame.maxX
            let a = row.x(at: first), b = last >= end ? edge : row.x(at: last)
            let rect = CGRect(x: min(a, b), y: row.frame.minY, width: max(abs(b - a), 4), height: row.frame.height)
            guard let block = frame(of: line.ref.path) else { return rect }
            let visible = rect.intersection(block.insetBy(dx: -4, dy: -4))
            return visible.isNull ? nil : visible
        }
    }

    func closestPosition(to point: CGPoint) -> UITextPosition? {
        func distance(to frame: CGRect) -> CGFloat {
            hypot(max(frame.minX - point.x, 0, point.x - frame.maxX), 4 * max(frame.minY - point.y, 0, point.y - frame.maxY))
        }
        var best: (distance: CGFloat, offset: Int)?
        for line in text.lines {
            if line.children == nil {
                guard let frame = frame(of: line.ref.path), distance(to: frame) < best?.distance ?? .infinity else { continue }
                best = (distance(to: frame), line.start + (point.y < frame.midY ? 0 : 1))
                continue
            }
            guard let shown = lines[line.ref.path] else { continue }
            let block = frame(of: line.ref.path)
            for (index, row) in shown.enumerated() {
                // Beside a short line the finger is still at it, as wide as its block is.
                let across = block.map { CGRect(x: $0.minX, y: row.frame.minY, width: $0.width, height: row.frame.height) } ?? row.frame
                guard distance(to: across) < best?.distance ?? .infinity else { continue }
                // A wrapped line's end is the next one's start: the place before its last character is the last here. At a
                // line break the end is a place of its own.
                let next = index + 1 < shown.count ? shown[index + 1].start : line.length + 1
                var places = row.stops.map { (offset: $0.offset, x: $0.x) }
                if next > line.length || next > 0 && text.string.character(at: line.start + next - 1) == 10 { places.append((next - 1, row.x(at: .max))) }
                let nearest = places.min { abs($0.x - point.x) < abs($1.x - point.x) }
                best = (distance(to: across), line.start + min(nearest?.offset ?? 0, line.length))
            }
        }
        return best.map { Position($0.offset) }
    }

    func closestPosition(to point: CGPoint, within range: UITextRange) -> UITextPosition? {
        guard let range = range as? Range, let position = closestPosition(to: point) as? Position else { return nil }
        return Position(min(max(position.offset, range.from), range.to))
    }

    func characterRange(at point: CGPoint) -> UITextRange? {
        guard let position = closestPosition(to: point), let next = self.position(from: position, offset: 1) else { return nil }
        return textRange(from: position, to: next)
    }
}
