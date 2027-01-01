import SwiftUI
import DocmostKit

/// All document blocks (top level lazy); text blocks turn into an editor when tapped.
struct DocumentBody: View {
    static let spacing: CGFloat = 12
    let model: DocumentModel
    @State private var values = BlockValues()

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Self.spacing) {
            ForEach(model.topLevel) { entry in
                if entry.node.type == "footnotes" {
                    // Id so the page scrolls here first when the cursor jumps into a footnote.
                    FootnotesNodeView(model: model, node: entry.node, ref: entry.ref)
                        .id(entry.ref.anchorId)
                } else {
                    NodeView(model: model, node: entry.node, ref: entry.ref)
                        .modifier(BlockDragModifier(model: model, entry: entry))
                        // Outermost: scrolling to a block the lazy list hasn't built yet finds its id only there.
                        .id(entry.ref.anchorId)
                }
            }
        }
        // Weak: with VoiceOver the editor lies in here, and SwiftUI keeps its environment (`ReleasedActions`).
        .mediaViewer { [weak model] in model.map { ContentParser.parse($0.document) } ?? .empty }
        .blockPresentations()
        .keepsDownloads()
        .environment(\.blockValues, values)
    }
}

/// Children of a container (quote, callout, list item, cell, …).
struct NodeListView: View {
    let model: DocumentModel
    let nodes: [PMNode]
    let parentPath: [Int]
    var spacing: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(NodeEntry.entries(nodes, parentPath: parentPath)) { entry in
                if Self.goByBackspace.contains(entry.node.type) {
                    NodeView(model: model, node: entry.node, ref: entry.ref)
                } else {
                    // As on the top level: a PDF put into a callout with "/" could only go with the callout.
                    NodeView(model: model, node: entry.node, ref: entry.ref)
                        .modifier(BlockSelectionModifier(model: model, entry: entry))
                }
            }
        }
        .environment(\.blockSpacing, spacing)
    }

    /// Blocks in a container that Backspace takes away, which are never selected: text, a list item by item, a quote line
    /// by line, a toggle from its title, an emptied callout or code block (`backspacePlan`, keys.ts). Containers hand on
    /// only blocks, never a column or a toggle's content. An image, a divider or a formula goes by Backspace only from a
    /// line right after it, which it may not have: a tap shows its menu, or the formula's editor.
    private static let goByBackspace = PMNode.editableTextTypes.union(PMNode.listTypes).union(["callout", "blockquote", "details", "codeBlock"])
}

struct NodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef

    var body: some View {
        if PMNode.listTypes.contains(node.type) {
            block
        } else {
            block.modifier(BlockRangeMark(model: model, path: ref.path))
        }
    }

    @ViewBuilder private var block: some View {
        switch node.type {
        // As in the reader: each level is a view in a view.
        case _ where ref.path.count > ContentParser.maxDepth:
            TooDeepView()
        case "paragraph", "heading", "detailsSummary":
            TextNodeView(model: model, node: node, ref: ref, isEditing: model.active?.ref == ref)
        case "bulletList", "orderedList":
            ListNodeView(model: model, node: node, ref: ref)
        case "taskList":
            TaskListNodeView(model: model, node: node, ref: ref)
        case "blockquote":
            BlockquoteView { NodeListView(model: model, nodes: node.children, parentPath: ref.path) }
        case "callout":
            CalloutNodeView(model: model, node: node, ref: ref)
        case "details":
            ToggleNodeView(model: model, node: node, ref: ref)
        case "detailsContent":
            NodeListView(model: model, nodes: node.children, parentPath: ref.path)
        case "codeBlock":
            if node.string("language") == "mermaid", model.active?.ref != ref {
                // A tap opens the code. On the diagram `MermaidView` takes it: its web view keeps taps from this gesture.
                let edit = model.isEditable ? SelectBlockAction { model.activate(ref, node: node) } : nil
                ReaderNodeView(node: node)
                    .onTapGesture { edit?() }
                    .environment(\.selectBlock, edit)
            } else {
                CodeNodeView(model: model, node: node, ref: ref)
            }
        case "table":
            TableNodeView(model: model, node: node, ref: ref)
        case "horizontalRule":
            LineNodeView(label: Text("Divider"), hint: Text("Shows the divider's actions"), id: "divider") {
                Rectangle().fill(.themeLine).frame(height: 1.5).padding(.vertical, 6)
            }
        case "pageBreak":
            LineNodeView(label: Text("Page break"), hint: Text("Shows the page break's actions"), id: "page-break-line") {
                PageBreakView()
            }
        case "columns":
            ColumnsNodeView(model: model, node: node, ref: ref)
        case "transclusionSource":
            SyncedBlockNodeView(model: model, node: node, ref: ref)
        case "transclusionReference":
            SyncedReferenceNodeView(model: model, node: node, ref: ref)
        case "drawio", "excalidraw":
            DiagramNodeView(model: model, node: node)
        case "mathBlock":
            MathBlockNodeView(model: model, node: node, ref: ref)
        case "embed":
            EmbedNodeView(model: model, node: node, ref: ref)
        case "tabs":
            TabsNodeView(model: model, node: node, ref: ref)
        case "subpages":
            SubpagesNodeView(model: model, node: node, ref: ref)
        default:
            ReaderNodeView(node: node)
        }
    }
}

/// A divider or a page break while editing: a tap selects it, as the web's, and its menu shows (`BlockMenu`). To VoiceOver
/// it is an element, as the web's line is a separator.
private struct LineNodeView<Line: View>: View {
    let label: Text
    let hint: Text
    let id: String
    @ViewBuilder let line: Line
    @Environment(\.selectBlock) private var selectBlock
    /// How far a tap beyond the line reaches: the line alone, about 13 points high, is hard to hit.
    @Environment(\.blockSpacing) private var spacing

    var body: some View {
        let element = line.accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityIdentifier(id)
        if let selectBlock {
            element.selectsBlock(selectBlock, hint: hint, reach: spacing)
        } else {
            element
        }
    }
}

/// Blocks without native editing (images, media, mermaid previews, filled embeds and diagrams, …), via the reader.
struct ReaderNodeView: View {
    let node: PMNode

    var body: some View {
        if let block = ContentParser.parse(PMNode(type: "doc", content: [node])).blocks.first {
            BlockView(block: block)
                .environment(\.listDepth, 0)
        }
    }
}

// MARK: - Text

struct TextNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    /// Active. Set by NodeView so inactive blocks don't observe `active` and aren't rebuilt on every switch.
    let isEditing: Bool
    @Environment(\.renderContext) private var context
    @Environment(\.pageFind) private var find
    @Environment(\.paragraphFont) private var paragraphFont
    @Environment(\.fontResolutionContext) private var fontContext
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.linkPreviews) private var linkPreviews

    private var fontLeading: CGFloat { CTFontGetLeading(font.resolve(in: fontContext).ctFont) }

    private var font: Font {
        switch node.type {
        case "heading": return HeadingView.font(level: node.int("level") ?? 1)
        case "detailsSummary": return .body.weight(.medium)
        default: return paragraphFont ?? .body
        }
    }

    private var align: TextAlign? { node.string("textAlign").flatMap(TextAlign.init(rawValue:)) }
    private var indent: CGFloat { CGFloat(min(max(node.int("indent") ?? 0, 0), 8)) * 24 }
    private var headingTop: CGFloat { node.type == "heading" && (node.int("level") ?? 1) <= 2 ? 8 : 0 }

    var body: some View {
        if isEditing {
            let isActive = model.active?.ref == ref
            VStack(alignment: .leading, spacing: 6) {
                if PageEditor.editsInBlock(voiceOver: voiceOver) {
                    ActiveTextEditor(model: model, ref: ref, font: font)
                        // Its own height, not the row's: beside a checkbox it took the checkbox's.
                        .fixedSize(horizontal: false, vertical: true)
                        // The text view puts the font's leading below every line, the reader only between lines:
                        // without the last one the editor is as tall as the reader's text, so the blocks below don't move.
                        .padding(.bottom, -fontLeading)
                        .multilineTextAlignment(align.textAlignment)
                } else {
                    // The page's one editor (`PageEditor`) lies on this text.
                    EditorSlot(model: model, ref: ref, text: model.activeText, font: font, alignment: align)
                }
                if isActive, model.showsInsertMenu {
                    InsertMenuView(model: model)
                } else if isActive, model.mentionQuery != nil {
                    MentionMenuView(model: model)
                }
            }
            .padding(.leading, indent)
            .padding(.top, headingTop)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DocumentModel.documentSpace)) } action: { frame in
                if model.active?.ref == ref { model.activeBlockFrame = frame }
            }
            .onChange(of: EditorStyle(font: font, leading: fontLeading, alignment: align.textAlignment), initial: true) { _, style in
                guard model.active?.ref == ref else { return }
                model.editorStyle = style
                model.activeFont = style.font
            }
        } else {
            let inlines = ContentParser.inlines(of: node)
            let holdsTarget = find?.revealTarget?.ref == ref
            Group {
                if inlines.isEmpty {
                    Text(" ")
                } else {
                    // Only a heading: any style set here would undo the grey of a done task.
                    node.type == "heading" ? Text(displayed(inlines)).foregroundStyle(.themeInk) : Text(displayed(inlines))
                }
            }
            .font(font)
            .modifier(ReportsLines(model: model, path: ref.path))
            .loadsLinkPreviews(for: inlines)
            .multilineTextAlignment(align.textAlignment)
            .frame(maxWidth: .infinity, alignment: align.frameAlignment)
            .padding(.leading, indent)
            .padding(.top, headingTop)
            // Report the frame while this block holds find's current match or a comment's passage (the page goes there).
            .onGeometryChange(for: CGRect?.self) { holdsTarget ? $0.frame(in: .named(DocumentModel.documentSpace)) : nil } action: { frame in
                if let frame { find?.currentFrame = (ref, frame) }
            }
            .contentShape(Rectangle())
            .modifier(LongPressSelects(model: model, ref: ref))
            .simultaneousGesture(SpatialTapGesture().onEnded { tapped(at: $0.location) })
            .modifier(LongPressPlacesCaret(model: model) { location in
                model.activate(ref, node: node, cursor: .point(caretPoint(location)))
            })
            // A transform, not `@Environment`: the page renews its action each edit, which would rebuild every block.
            .transformEnvironment(\.openURL) { openURL in
                let page = openURL
                openURL = OpenURLAction { url in
                    model.linkTapped = (ref, .now)
                    page(url)
                    return .handled
                }
            }
            .accessibilityAddTraits(node.type == "heading" ? .isHeader : [])
            .accessibilityHint(model.isEditable ? Text("Double tap to edit") : Text(""))
        }
    }

    /// Text as in the reader, with find matches highlighted.
    private func displayed(_ inlines: [Inline]) -> AttributedString {
        // Editable: tapping a status or math atom opens its sheet (link carries block and atom index).
        var builder = InlineTextBuilder(baseURL: context.baseURL, font: font, previewTitle: { linkPreviews?.preview(for: $0)?.title })
        if model.isEditable { builder.atomLinkBlock = ref.identity }
        var text = builder.attributedString(for: inlines)
        if let find { FindMatcher.highlight(&text, find: find, ref: ref) }
        return text
    }

    /// `location`: in this view, whose text starts after the indent and the heading's top padding.
    private func tapped(at location: CGPoint) {
        // A link tap sets `linkTapped`: don't also activate the editor. Only a link of this block opened just now
        // counts: one opened without a tap (VoiceOver rotor, keyboard) or late must not swallow a later tap.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            if let link = model.linkTapped, link.ref == ref, link.at.timeIntervalSinceNow > -1 {
                model.linkTapped = nil
                return
            }
            // The caret goes where the finger was, as on the web. VoiceOver taps the block's center: the end fits better.
            if model.isEditable {
                model.activate(ref, node: node, cursor: UIAccessibility.isVoiceOverRunning ? .end : .point(caretPoint(location)))
            }
        }
    }

    /// `location` in this view relative to its text, which starts after the indent and the heading's top padding.
    private func caretPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(x: location.x - indent, y: location.y - headingTop)
    }
}

/// While a block is edited, a long press on another text puts the caret where the finger was, as a long press in a text
/// does (in the edited one, the text view itself shows the magnifier). Blocks aren't dragged then (`BlockDragModifier`).
private struct LongPressPlacesCaret: ViewModifier {
    let model: DocumentModel
    let place: (CGPoint) -> Void

    func body(content: Content) -> some View {
        content.gesture(
            LongPressGesture(minimumDuration: 0.3).sequenced(before: DragGesture(minimumDistance: 0))
                .onEnded { value in
                    if case .second(true, let drag?) = value { place(drag.location) }
                },
            including: model.hasActiveBlock ? .all : .subviews
        )
    }
}

/// On a page that isn't edited a long press on text selects the word there, on into other blocks by its handles, to copy
/// it (`PageSelectionView`). Elsewhere, and with VoiceOver, iOS's own copying of the text stays.
private struct LongPressSelects: ViewModifier {
    let model: DocumentModel
    let ref: NodeRef

    func body(content: Content) -> some View {
        if model.isEditable || model.selectsWholeBlocks {
            content.textSelection(.enabled)
        } else {
            content.gesture(LongPress { model.selectWord(in: ref, at: $0) })
        }
    }

    /// Says where on the page the finger rests as soon as the press is long enough: SwiftUI's own tells no place, and one
    /// followed by a drag only once the finger moves.
    private struct LongPress: UIGestureRecognizerRepresentable {
        let action: (CGPoint) -> Void

        func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer { UILongPressGestureRecognizer() }

        func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
            if recognizer.state == .began { action(context.converter.location(in: .named(DocumentModel.documentSpace))) }
        }
    }
}

// MARK: - Lists

/// A bullet or numbered list. The items of a list on the page's top level are elements of their own
/// (`DocumentModel.elements`): each moves by long-press and drag, as the web's handle takes each item.
struct ListNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.listDepth) private var depth
    @Environment(\.orderedListDepth) private var orderedDepth

    var body: some View {
        let widest = ListBlockView.widest(node.children.indices.map(marker(index:)))
        VStack(alignment: .leading, spacing: 6) {
            ForEach(NodeEntry.entries(node.children, parentPath: ref.path)) { item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    ListMarker(text: marker(index: item.ref.path.last ?? 0), widest: widest)
                    NodeListView(model: model, nodes: item.node.children, parentPath: item.ref.path, spacing: 6)
                        .environment(\.listDepth, depth + 1)
                        .environment(\.orderedListDepth, orderedDepth + (node.type == "orderedList" ? 1 : 0))
                        .movesAsElement(item, of: ref, model: model)
                }
            }
        }
        .padding(.leading, depth == 0 ? 0 : 4)
    }

    private func marker(index: Int) -> String {
        if node.type == "orderedList" {
            return ListBlockView.number(ContentParser.listStart(of: node) + index, depth: orderedDepth)
        }
        return ListBlockView.bullet(depth: depth)
    }
}

/// A checklist as on the web: a row per item, no card around them. Its items are elements of their own on the page's
/// top level, as a bullet list's (`ListNodeView`).
struct TaskListNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.listDepth) private var depth

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(NodeEntry.entries(node.children, parentPath: ref.path)) { item in
                let checked = item.node.bool("checked") == true
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Button {
                        Task { await model.toggleTask(itemPath: item.ref.path) }
                    } label: {
                        Image(systemName: checked ? "checkmark.square.fill" : "square")
                            .font(.title3)
                            .foregroundStyle(checked ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.themeMark))
                    }
                    .buttonStyle(.plain)
                    .disabled(!model.isEditable)
                    .accessibilityLabel(checked ? "Completed" : "Not completed")
                    NodeListView(model: model, nodes: item.node.children, parentPath: item.ref.path, spacing: 6)
                        .environment(\.listDepth, depth + 1)
                        .foregroundStyle(checked ? .secondary : .primary)
                        .movesAsElement(item, of: ref, model: model)
                }
            }
        }
    }
}

private extension View {
    /// An item's blocks, beside its bullet, number or checkbox, move the item of a top-level list `list` by long-press
    /// and drag and take drops (`BlockMoveModifier`). On them, not on the whole row: as a drag's source, the row gave its
    /// frame to the text for accessibility.
    @ViewBuilder
    func movesAsElement(_ item: NodeEntry, of list: NodeRef, model: DocumentModel) -> some View {
        if list.isTopLevel {
            modifier(BlockMoveModifier(model: model, entry: item))
        } else {
            self
        }
    }
}

// MARK: - Containers

extension PMNode {
    /// A callout's type: missing or unknown is info, as in the schema, web and reader.
    var calloutKind: CalloutKind { string("type").flatMap(CalloutKind.init(rawValue:)) ?? .info }
    /// The emoji the web's callout menu set; without one the type's symbol shows.
    var calloutIcon: String? { string("icon").flatMap { $0.isEmpty ? nil : $0 } }
}

struct CalloutNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef

    var body: some View {
        let kind = node.calloutKind
        HStack(alignment: .top, spacing: 10) {
            if let icon = node.calloutIcon {
                Text(icon).font(.title3)
            } else {
                EditorIcon(kind.icon, size: 22)
                    .foregroundStyle(kind.tint)
                    // VoiceOver reads it here though it's hidden, by its file's name without this.
                    .accessibilityLabel(Text(kind.title))
            }
            NodeListView(model: model, nodes: node.children, parentPath: ref.path)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(kind.tint.opacity(0.25)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("\(String(localized: kind.title)) callout"))
    }
}

struct ToggleNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @State private var isExpanded: Bool
    @Environment(\.pageFind) private var find

    init(model: DocumentModel, node: PMNode, ref: NodeRef) {
        self.model = model
        self.node = node
        self.ref = ref
        // Not on an editable page, which follows the stored state: opened by the reader before it was editable, a toggle
        // stored closed would show open there, and its arrow, storing "closed" once more, wouldn't close it.
        let kept = model.isEditable ? nil : model.readerToggles[ref.path]
        self._isExpanded = State(initialValue: kept ?? node.bool("open") ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button {
                    if model.isEditable {
                        // Stored in the document like on the web; the view follows it below.
                        Task { await model.setAttributes(of: NodeRef(path: ref.path, id: nil), ["open": .bool(!isExpanded)]) }
                    } else {
                        withAnimation(.snappy) { isExpanded.toggle() }
                        // Kept by the model: the view is made anew when it scrolls back into the page.
                        model.readerToggles[ref.path] = isExpanded
                    }
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
                if let summary = node.children.first {
                    NodeView(model: model, node: summary, ref: NodeRef(path: ref.path + [0], node: summary))
                }
            }
            if showsContent {
                // Numbered before dropping the summary: content starts at index 1, and edits address blocks by path.
                ForEach(NodeEntry.entries(node.children, parentPath: ref.path).dropFirst()) { entry in
                    NodeView(model: model, node: entry.node, ref: entry.ref)
                }
                .padding(.leading, 30)
            }
        }
        // No card around it, as on the web: the arrow and the indented content show what belongs to it.
        .frame(maxWidth: .infinity, alignment: .leading)
        // Editable pages follow the stored state, also a collaborator's; read-only pages keep their own (web parity).
        .onChange(of: model.isEditable ? node.bool("open") ?? false : nil) { _, open in
            if let open { withAnimation(.snappy) { isExpanded = open } }
            // Closed with the cursor inside: editing ends, as the content's editor used to vanish with it.
            if open == false, let active = model.active?.ref.path, active.starts(with: ref.path + [1]) { model.deactivate() }
        }
    }

    /// The content shows while the toggle is open, and while a collapsed one holds a match of the page's search, as on the
    /// web, which shows it without opening the toggle. The arrow keeps the toggle's own state, so a tap on it opens or
    /// closes the toggle visibly (the web turns the arrow too, and its first tap changed nothing to see). A line tapped
    /// among the matches stays while it's edited: the tap ends the search.
    private var showsContent: Bool {
        // Both read every time: behind `||` they went unread while the toggle was open, so the view didn't depend on them,
        // and collapsing it while its line was edited left the content shown after editing ended.
        let found = find?.holdsMatch(inside: ref.path + [1]) == true
        let edited = model.active?.ref.path.starts(with: ref.path + [1]) == true
        return isExpanded || found || edited
    }
}

// MARK: - Code

struct CodeNodeView: View {
    @Bindable var model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.pageFind) private var find
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.fontResolutionContext) private var fontContext
    @State private var copied = false

    private static let codeFont = Font.system(.callout, design: .monospaced)
    private var isActive: Bool { model.active?.ref == ref }
    private var code: String { isActive ? model.activeCode : node.plainText }

    /// The numbers of the code's lines, one per line; an empty block has a line 1 too.
    static func lineNumbers(of code: String) -> String {
        let count = code.reduce(into: 1) { count, character in if character == "\n" { count += 1 } }
        return (1...count).map(String.init).joined(separator: "\n")
    }

    /// Code as in the reader, in its syntax colors (`colored`), with find matches highlighted.
    private func displayed(_ colored: AttributedString) -> AttributedString {
        var text = code.isEmpty ? AttributedString(" ") : colored
        if let find { FindMatcher.highlight(&text, find: find, ref: ref) }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let language = node.string("language"), !language.isEmpty {
                    Chip(text: language)
                }
                Spacer()
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            if isActive {
                VStack(alignment: .leading, spacing: 0) {
                    Group {
                        if PageEditor.editsInBlock(voiceOver: voiceOver) {
                            ActiveTextEditor(model: model, ref: ref, font: Self.codeFont, isCode: true)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            // The page's one editor lies on this code, as on a text block's text (`TextNodeView`).
                            EditorSlot(model: model, ref: ref, text: AttributedString(code), font: Self.codeFont)
                        }
                    }
                    // Where the code block's own editor drew the code: inside its 8 pt padding and its text view's
                    // insets (8 pt vertical, 5 pt horizontal), at least 60 pt tall with them.
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 16)
                    .onChange(of: EditorStyle(font: Self.codeFont, leading: CTFontGetLeading(Self.codeFont.resolve(in: fontContext).ctFont),
                                              alignment: .leading, isCode: true), initial: true) { _, style in
                        if isActive { model.editorStyle = style }
                    }
                    // "+" from the keyboard toolbar: insert menu below the code (inserts after the block).
                    if isActive, model.showsPlusMenu {
                        InsertMenuView(model: model)
                            .padding([.horizontal, .bottom], 8)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(DocumentModel.documentSpace)) } action: { frame in
                    if isActive { model.activeBlockFrame = frame }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    HStack(alignment: .top, spacing: 12) {
                        // One text in the code's font, so every number lies on its line: a text per number put them one
                        // line's height apart, less than the code's lines are, and each sat further above its line than
                        // the one before. One text also lays out a pasted log of thousands of lines without the pause a
                        // text per line made.
                        Text(verbatim: Self.lineNumbers(of: code))
                            .multilineTextAlignment(.trailing)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            // The code is what VoiceOver reads, not a number per line before it.
                            .accessibilityHidden(true)
                        // Colored when it isn't being edited: the page's one editor shows its text in one color.
                        HighlightedCode(code: code, language: node.string("language")) { colored in
                            Text(displayed(colored))
                                .font(.system(.callout, design: .monospaced))
                                .modifier(ReportsLines(model: model, path: ref.path))
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(12)
                }
                .contentShape(Rectangle())
                .onTapGesture { if model.isEditable { model.activate(ref, node: node) } }
                .onGeometryChange(for: CGRect?.self) { [holdsTarget = find?.revealTarget?.ref == ref] in
                    holdsTarget ? $0.frame(in: .named(DocumentModel.documentSpace)) : nil
                } action: { frame in
                    if let frame { find?.currentFrame = (ref, frame) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.themeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Table

/// A table; while a cell is edited, the keyboard toolbar has its actions ("Table").
struct TableNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    /// In a table around this one, which shows the menu then: it would cut it off here.
    @Environment(\.isInTable) private var isNested

    var body: some View {
        let grid = TableGrid(table: node)
        ScrollView(.horizontal, showsIndicators: true) {
            TableGridLayout {
                ForEach(Array(NodeEntry.entries(node.children, parentPath: ref.path).enumerated()), id: \.element.id) { rowIndex, row in
                    ForEach(Array(NodeEntry.entries(row.node.children, parentPath: row.ref.path).enumerated()), id: \.element.id) { cellIndex, cell in
                        TableCellNodeView(model: model, cell: cell)
                            .layoutValue(key: TableCellArea.self, value: grid.areas[rowIndex][cellIndex])
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.themeLine))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .environment(\.isInTable, true)
        }
        .overlayPreferenceValue(SelectedInTable.self) { bounds in
            if !isNested, let bounds, let path = model.markedBlockPath, let block = model.node(at: path) {
                GeometryReader { proxy in
                    MenuOverBlock(block: proxy[bounds]) {
                        BlockMenu(model: model, entry: NodeEntry(ref: NodeRef(path: path, node: block), node: block))
                    }
                }
            }
        }
    }
}

/// Puts a selected block's menu over the block, as far above it as elsewhere on the page (`BlockSelectionModifier`), and
/// within the width the table shows.
private struct MenuOverBlock: Layout {
    let block: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let menu = subviews.first else { return }
        let size = menu.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let x = max(min(block.midX - size.width / 2, bounds.width - size.width), 0)
        menu.place(at: CGPoint(x: bounds.minX + x, y: bounds.minY + block.minY - 12), anchor: .bottomLeading, proposal: ProposedViewSize(size))
    }
}

private struct TableCellNodeView: View {
    let model: DocumentModel
    let cell: NodeEntry

    private var isHeader: Bool { cell.node.type == "tableHeader" }
    private var width: CGFloat? {
        guard let widths = cell.node.attr("colwidth")?.arrayValue?.compactMap(\.doubleValue), !widths.isEmpty else { return nil }
        let total = widths.reduce(0, +)
        return total > 0 ? CGFloat(total) : nil
    }

    var body: some View {
        TableCellWidth(fixed: width) {
            NodeListView(model: model, nodes: cell.node.children, parentPath: cell.ref.path, spacing: 4)
                .environment(\.paragraphFont, isHeader ? .body.bold() : nil)
                .padding(8)
        }
        // Cells stretch to the column's widest and the row's tallest so borders line up with multi-line cells.
        .frame(maxWidth: .infinity, minHeight: 36, maxHeight: .infinity, alignment: .topLeading)
        .background(TableCellView.background(name: cell.node.string("backgroundColorName"), hex: cell.node.string("backgroundColor"), isHeader: isHeader))
        .border(.themeLine, width: 0.5)
    }
}
