import SwiftUI
import DocmostKit

/// The page's one text editor, lying on the active block's text (paragraph, heading, toggle title, code; the block keeps
/// its place with a hidden copy, `EditorSlot`). It stays the same view while the active block changes, so focus, the
/// keyboard and its state stay and the caret moves at once; one editor per block made iOS hand focus over at every Return.
struct PageEditor: View {
    let model: DocumentModel
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    /// With VoiceOver the text is edited in its block instead (`TextNodeView`): VoiceOver reads the page in order,
    /// and this editor lies outside it, so it came before the page's heading. On Return the keyboard then briefly
    /// hides, as focus moves to the next block's editor.
    static func editsInBlock(voiceOver: Bool) -> Bool {
        #if DEBUG
        voiceOver || DebugLaunch.editsInBlock
        #else
        voiceOver
        #endif
    }

    var body: some View {
        if !Self.editsInBlock(voiceOver: voiceOver), let active = model.active, let place = model.editorFrame {
            ActiveTextEditor(model: model, ref: active.ref, font: model.editorStyle.font, isCode: model.editorStyle.isCode)
                // Its own height, not the row's: beside a checkbox it took the checkbox's.
                .fixedSize(horizontal: false, vertical: true)
                // The text view puts the font's leading below every line, the reader only between lines: without the
                // last one the editor is as tall as the reader's text, so the blocks below don't move.
                .padding(.bottom, -model.editorStyle.leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if place.ref == active.ref { model.editorHeight = (active.ref, height) }
                }
                .multilineTextAlignment(model.editorStyle.alignment)
                .frame(width: place.frame.width, alignment: .topLeading)
                // Until the new block reports its place, the editor would show the new text at the old one.
                .opacity(place.ref == active.ref ? 1 : 0)
                .offset(x: place.frame.minX, y: place.frame.minY)
        }
    }
}

/// Where `PageEditor` lies in the active block: the block's text, hidden, keeps the block's place and size as the reader
/// would show the text (the editor draws it the same) and tells the editor where to lie (`editorFrame`). Its height is
/// the one the editor draws the text at (`editorHeight`): the copy breaks lines on its own. An empty text gets a space's
/// height, as in the reader. Text and code blocks share it; each reports its own frame with its menus besides
/// (`activeBlockFrame`), which the keyboard centering goes by.
struct EditorSlot: View {
    let model: DocumentModel
    let ref: NodeRef
    let text: AttributedString
    let font: Font
    var alignment: TextAlign?

    var body: some View {
        Text(text.characters.isEmpty ? AttributedString(" ") : text)
            .font(font)
            .multilineTextAlignment(alignment.textAlignment)
            .modifier(ReportsLines(model: model, path: ref.path))
            .frame(maxWidth: .infinity, alignment: alignment.frameAlignment)
            .frame(height: model.editorHeight?.ref == ref ? model.editorHeight?.height : nil, alignment: .top)
            .hidden()
            .accessibilityHidden(true)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DocumentModel.documentSpace)) } action: { frame in
                if model.active?.ref == ref { model.editorFrame = (ref, frame) }
            }
    }
}

/// The text editor in `PageEditor`.
struct ActiveTextEditor: View {
    @Bindable var model: DocumentModel
    let ref: NodeRef
    let font: Font
    var isCode = false

    private var isActive: Bool { model.active?.ref == ref }

    var body: some View {
        TextEditor(text: text, selection: selection)
            .attributedTextFormattingDefinition(EditorText.Scope.self)
            .font(font)
            .foregroundStyle(model.active?.type == "heading" ? AnyShapeStyle(.themeInk) : AnyShapeStyle(Color.primary))
            .autocorrectionDisabled(isCode)
            .textInputAutocapitalization(isCode ? .never : .sentences)
            // No caret until `applyCursor` places it: focus comes first, and the caret would show at the end and jump. And no
            // handles and highlight once the selection goes on into other blocks, which has its own (`PageSelectionView`).
            .tint(isActive && (model.cursorRequest != nil || model.selectsBlocks) ? Color.clear : Color.accentColor)
            .scrollDisabled(true)
            .scrollContentBackground(.hidden)
            // Cancels the text area's 8 pt vertical and 5 pt horizontal insets: the text stays where it sat before
            // the tap and the block or table row doesn't grow.
            .padding(.vertical, -8)
            .padding(.horizontal, -5)
            .accessibilityIdentifier(isActive ? "active-editor" : "idle-editor")
            .accessibilityHidden(!isActive)
            .modifier(EditorFocus(model: model, ref: ref, onFocus: {
                // Pasting a copied synced block embeds it instead of inserting its markup as text.
                let model = model
                EditorPasteProxy.install { reference in
                    model.pasteSyncedReferenceIntoActive(reference)
                } onLink: { link in
                    model.pasteLink(link)
                } onBlocks: { copied in
                    model.pasteBlocks(copied.blocks, from: copied.server)
                } onPictures: { pictures in
                    model.pastePictures(pictures)
                }
                // Said where it isn't so: the page then keeps the text view it had, or none (see `removeMark`'s notice).
                if !(FirstResponder.current is UITextView) { AppLog.ui.notice("Editor: no text view is first responder as the focus comes") }
                if let view = FirstResponder.current as? UITextView {
                    model.editorTextView = view
                    TextInputHooks.install(on: view)
                    // In its block (VoiceOver) the editor may lie in a table's own scroll view, not the page's.
                    if !PageEditor.editsInBlock(voiceOver: UIAccessibility.isVoiceOverRunning) { model.blockRangeDrag.attach(to: view) }
                    TextInputHooks.selectBlocks = { [weak model] in
                        model?.startBlockRange()
                        model?.selectionTakesOver()
                    }
                    TextInputHooks.onBackspaceAtStart = { [weak model] view in
                        guard let model, view === model.editorTextView else { return false }
                        return model.backspaceAtStart()
                    }
                    TextInputHooks.holdsKey = { [weak model] view, key in
                        guard let model, view === model.editorTextView, model.active != nil || model.isSwitchingByTyping else { return false }
                        // Not with a keyboard that composes letters: the first of them would go in on its own.
                        let language = view.textInputMode?.primaryLanguage ?? ""
                        return !["ja", "zh", "yue", "ko"].contains { language.hasPrefix($0) } && model.heldKeys.take(key)
                    }
                    // The page's selection, which the comment sheet quotes, as the toolbar's Comment button does.
                    TextInputHooks.commentsOnSelection = { [weak model] view in
                        guard let model, view === model.editorTextView else { return false }
                        return model.canCommentOnSelection
                    }
                    TextInputHooks.commentOnSelection = { [weak model] _ in model?.editsComment = true }
                    // Only while a block is edited: otherwise the keys go on as without the editor.
                    TextInputHooks.takesKey = { [weak model] view, key in
                        guard let model, view === model.editorTextView, model.isEditable, model.active != nil else { return false }
                        return key.map { model.takesKey($0, in: view) } ?? true
                    }
                    TextInputHooks.onKey = { [weak model] view, action in
                        guard let model, view === model.editorTextView else { return }
                        model.afterHeldKeys { model.handleKey(action) }
                    }
                    TextInputHooks.onUndo = { [weak model] view, redo in
                        // Asked again: shaking's alert waits for its tap, and the page may be read-only by then.
                        guard let model, view === model.editorTextView, model.isEditable, model.active != nil else { return }
                        model.afterHeldKeys { Task { if redo { await model.redo() } else { await model.undo() } } }
                    }
                }
            }))
            .onAppear { if isActive { applyCursor() } }
            .onChange(of: model.cursorRequests) { _, _ in if isActive { applyCursor() } }
            .onChange(of: model.activeText) { _, _ in
                guard isActive else { return }
                // Each answers only for its kind of block.
                model.activeTextChanged()
                model.activeCodeChanged()
            }
            .onChange(of: model.activeSelection) { _, _ in if isActive { model.activeSelectionChanged() } }
            .onChange(of: isCode) { _, _ in
                // The keyboard takes changed traits (autocorrection, capitalization) only after a reload.
                DispatchQueue.main.async { FirstResponder.current?.reloadInputViews() }
            }
            // Outside the editor's own modifiers, so its identifier stays on the text view alone.
            .overlay(alignment: .topLeading) { EditorPlaceholder(model: model, ref: ref, font: font, isCode: isCode) }
    }

    private var text: Binding<AttributedString> {
        isActive ? $model.activeText : .constant(AttributedString())
    }

    private var selection: Binding<AttributedTextSelection> {
        isActive ? $model.activeSelection : .constant(AttributedTextSelection())
    }

    private func applyCursor() {
        guard let request = model.cursorRequest else { return }
        Task { @MainActor in
            // After this update: the editor has focus already but shows the new block's text only then.
            try? await Task.sleep(for: .zero)
            guard model.cursorRequest == request else { return }
            var resolved = request
            if case .point(let point) = request {
                resolved = await Self.offset(at: point, in: String(model.activeText.characters)).map { .offset($0) } ?? .end
                guard model.cursorRequest == request else { return }
            }
            let text = model.activeText
            let characters = text.characters
            let index: AttributedString.Index
            switch resolved {
            case .start:
                index = text.startIndex
            case .end, .point:
                index = text.endIndex
            case .offset(let offset):
                index = characters.index(text.startIndex, offsetBy: min(offset, characters.count))
            }
            let cursor = AttributedTextSelection(insertionPoint: index)
            // Here too: where the cursor is there already, `activeSelectionChanged` isn't called.
            model.activeSelection = EditorText.pastLink(cursor, in: text) ?? cursor
            model.cursorRequest = nil
        }
    }

    /// Character offset under `point` (relative to the text's top left), by the focused text view's own layout once
    /// it shows `text`; `nil` if it doesn't within half a second (focus still on the previous block's editor).
    private static func offset(at point: CGPoint, in text: String) async -> Int? {
        for _ in 0..<5 {
            if let view = FirstResponder.current as? UITextView, view.text == text {
                view.layoutIfNeeded()
                // The editor's negative padding cancels these insets, so its text lies where the reader's was.
                let inset = view.textContainerInset, padding = view.textContainer.lineFragmentPadding
                guard let position = view.closestPosition(to: CGPoint(x: point.x + inset.left + padding, y: point.y + inset.top))
                else { return nil }
                let utf16 = view.offset(from: view.beginningOfDocument, to: position)
                return text.distance(from: text.startIndex, to: text.utf16.index(text.startIndex, offsetBy: min(max(utf16, 0), text.utf16.count)))
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// Text and code editor focus: taken once the editor is in the window, reported to the model, retaken after a sheet.
private struct EditorFocus: ViewModifier {
    let model: DocumentModel
    let ref: NodeRef
    var onFocus: () -> Void = {}
    @FocusState private var focused: Bool
    /// Per-instance id: an editor SwiftUI rebuilds gets a new one.
    @State private var instance = UUID()

    private var isActive: Bool { model.active?.ref == ref }

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .background {
                FocusWhenInWindow { if isActive, !model.editsInSheet { focused = true } }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused { onFocus() }
                model.editorFocusChanged(isFocused, instance: instance, ref: ref)
            }
            .onChange(of: model.editsInSheet) { _, editing in
                // After the link, comment or insert sheet (or emoji keyboard), editing continues in the same block.
                guard !editing, isActive else { return }
                focused = true
                // While the sheet is still dismissing, UIKit on device sometimes rejects focus: retry.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    if isActive, !model.editsInSheet, !focused { focused = true }
                }
            }
    }
}

/// The web's placeholder on the editor's empty line (`DocumentModel.activePlaceholder`), where the first letter goes.
/// A view of its own, so what it reads (the page's document, for the block around the line) doesn't update the editor:
/// read in the editor's body, every document event while the line is empty would update the text view too, as when a
/// Markdown mark turns the line while keys are on their way (`DocumentModel.turnLine`). One line: the overlay takes no
/// room, and a second line would lie over the block below.
private struct EditorPlaceholder: View {
    let model: DocumentModel
    let ref: NodeRef
    let font: Font
    let isCode: Bool
    @Environment(\.multilineTextAlignment) private var textAlignment

    var body: some View {
        if !isCode, model.active?.ref == ref, model.activeText.characters.isEmpty, let prompt = model.activePlaceholder {
            Text(prompt)
                .font(font)
                .foregroundStyle(Color(uiColor: .placeholderText))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: frameAlignment)
                .allowsHitTesting(false)
                .accessibilityIdentifier("editor-placeholder")
        }
    }

    /// Where a centered or right-aligned block's first letter goes.
    private var frameAlignment: Alignment {
        switch textAlignment {
        case .center: .center
        case .trailing: .trailing
        default: .leading
        }
    }
}
