import SwiftUI
import DocmostKit

/// A top-level block's "…" and its moving by long-press and drag. A list has the "…" as a block, and its items move one
/// by one (`ListNodeView`, `TaskListNodeView`), as the web's handle takes each item of a list.
struct BlockDragModifier: ViewModifier {
    let model: DocumentModel
    let entry: NodeEntry

    func body(content: Content) -> some View {
        if PMNode.listTypes.contains(entry.node.type) {
            content.modifier(BlockActionsModifier(model: model, entry: entry))
        } else {
            content.modifier(BlockActionsModifier(model: model, entry: entry)).modifier(BlockMoveModifier(model: model, entry: entry))
        }
    }
}

/// Where shown, a block's "…" button offers Duplicate, Delete and edit actions. Lists and code blocks have one too: the
/// keyboard toolbar's trash deletes the line with the cursor, and a whole list could only go item by item. Blocks in a
/// container have one where Backspace can't take them away (`NodeListView`).
struct BlockActionsModifier: ViewModifier {
    let model: DocumentModel
    let entry: NodeEntry
    @State private var showsActions = false

    /// Text gets its actions from the keyboard toolbar, synced blocks from their menu and the blocks a tap selects from
    /// theirs (`MediaMenu`); others from "…".
    private var showsMenuButton: Bool {
        if ["paragraph", "heading", "transclusionSource", "transclusionReference"].contains(entry.node.type) { return false }
        if Self.selectable.contains(entry.node.type) { return false }
        // A code block being edited shows its language bar on top; the button would cover it, and the toolbar deletes it.
        if entry.node.type == "codeBlock", model.active?.ref == entry.ref { return false }
        // A table shows its own "…" after its last column: on a wide one this corner would cover a cell.
        if entry.node.type == "table" { return false }
        // Active columns show their own bar on top; the button would cover it.
        if entry.node.type == "columns", model.activeAncestorPath(ofType: "columns") == entry.ref.path { return false }
        return true
    }

    /// The "…" of a list or toggle sits beside its first line, which has no room above it as a card has: up by the
    /// button's padding.
    private var lift: CGFloat { PMNode.listTypes.contains(entry.node.type) || entry.node.type == "details" ? -6 : 0 }

    /// A divider is thinner than its "…": centered on the line, the button keeps out of the blocks around it, which
    /// covered its lower half.
    private var corner: Alignment { entry.node.type == "horizontalRule" ? .trailing : .topTrailing }

    /// Selected by a tap, as on the web, they show their menu then (`MediaMenu`).
    private static let selectable: Set<String> = ["image", "video", "drawio", "excalidraw"]

    private var selects: Bool { model.isEditable && Self.selectable.contains(entry.node.type) }

    private var isMarked: Bool { model.markedBlockPath == entry.ref.path }

    /// The menu over the block's side: the web's sits centered over the image, video or diagram, which is as wide as it
    /// is here or narrower.
    private var menuAlignment: Alignment {
        switch entry.node.string("align") {
        case "left": .topLeading
        case "right": .topTrailing
        default: .top
        }
    }

    func body(content: Content) -> some View {
        // By `engine`, which the page keeps: `isEditable` turns true after the first sync, and switching branches
        // would rebuild every block (formulas re-render, media reload).
        if model.engine != nil {
            content
                .environment(\.showsBlockActions, model.isEditable && showsMenuButton)
                .environment(\.selectBlock, selects ? SelectBlockAction { model.selectBlock(entry.ref.path) } : nil)
                .environment(\.isSelectedBlock, isMarked)
                .accessibilityAddTraits(isMarked ? .isSelected : [])
                // Marked by Backspace in the empty line after it, as the web selects it: the next Backspace removes it.
                // Images, videos and diagrams are also marked by a tap.
                .overlay {
                    if isMarked {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2).padding(-4)
                    }
                }
                // Above the block, 8 points above the frame, as the web's: it doesn't move below at the screen's top. The
                // guide goes outside the `if`, where SwiftUI ignores it.
                .overlay(alignment: menuAlignment) {
                    Group {
                        if selects, isMarked {
                            MediaMenu(model: model, entry: entry)
                        }
                    }
                    .alignmentGuide(.top) { $0[.bottom] + 12 }
                }
                .overlay(alignment: corner) {
                    if model.isEditable, showsMenuButton {
                        BlockActionsButton {
                            model.deactivate()
                            showsActions = true
                        }
                        // On the button: iOS shows the actions as a popover from the view they're attached to.
                        .confirmationDialog("Block", isPresented: $showsActions, titleVisibility: .hidden) {
                            switch entry.node.type {
                            case "embed":
                                Button("Change Link") {
                                    let provider = EmbedProvider(rawValue: entry.node.string("provider") ?? "") ?? .iframe
                                    model.editorSheet = .embed(.edit(entry.ref), provider: provider, link: entry.node.string("src") ?? "")
                                }
                            case "mathBlock":
                                Button("Edit Equation") { model.editorSheet = .mathBlock(.edit(entry.ref), latex: entry.node.string("text") ?? "") }
                            case "integrationCard":
                                Button("Show as Mention") { Task { await model.showIntegrationCard(entry.ref, as: .mention) } }
                                Button("Show as URL") { Task { await model.showIntegrationCard(entry.ref, as: .link) } }
                            default:
                                EmptyView()
                            }
                            Button("Duplicate") { Task { await model.duplicate(entry.ref) } }
                            Button("Delete", role: .destructive) { Task { await model.delete(entry.ref) } }
                        }
                        .offset(y: lift)
                    }
                }
        } else {
            content
        }
    }
}

/// Long-press and drag an element of the page to move it, unless a block is being edited: a top-level block, or an item
/// of a top-level list (`DocumentModel.elements`).
struct BlockMoveModifier: ViewModifier {
    let model: DocumentModel
    let entry: NodeEntry
    @State private var height: CGFloat = 0
    @State private var isTargeted = false
    @State private var insertBefore = true

    func body(content: Content) -> some View {
        // By `engine`, as the "…" (`BlockActionsModifier`).
        if model.engine != nil {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .overlay(alignment: insertBefore ? .top : .bottom) {
                    if isTargeted {
                        Capsule()
                            .fill(Color.accentColor)
                            .frame(height: 3)
                            .offset(y: insertBefore ? -6 : 6)
                    }
                }
                .onDrag {
                    DragPayload.provider(BlockDropDelegate.prefix(model) + entry.ref.identity)
                }
                // While a block is edited, a long press belongs to the text (`LongPressPlacesCaret`), not to moving
                // blocks: they move through "Arrange Blocks" then. This one keeps the drag from starting elsewhere.
                .gesture(LongPressGesture(minimumDuration: 0.3), including: model.hasActiveBlock ? .all : .subviews)
                .onDrop(of: DragPayload.types, delegate: BlockDropDelegate(
                    model: model, ref: entry.ref, height: { height },
                    targeted: { isTargeted = $0 }, before: { insertBefore = $0 }
                ))
        } else {
            content
        }
    }
}

private struct BlockDropDelegate: DropDelegate {
    let model: DocumentModel
    let ref: NodeRef
    let height: () -> CGFloat
    let targeted: (Bool) -> Void
    let before: (Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        model.isEditable && info.hasItemsConforming(to: DragPayload.types)
    }

    func dropEntered(info: DropInfo) {
        targeted(true)
        before(info.location.y < height() / 2)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        before(info.location.y < height() / 2)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        targeted(false)
    }

    /// Carries the page: a block dragged from another window's page (iPad) must not move one here with its identity.
    static func prefix(_ model: DocumentModel) -> String { "docmost-block:\(model.page.id)/" }

    func performDrop(info: DropInfo) -> Bool {
        targeted(false)
        let insertBefore = info.location.y < height() / 2
        let model = model
        let ref = ref
        return DragPayload.load(info, prefix: Self.prefix(model)) { identity in
            Task { await model.moveBlock(identity: identity, relativeTo: ref, before: insertBefore) }
        }
    }
}
