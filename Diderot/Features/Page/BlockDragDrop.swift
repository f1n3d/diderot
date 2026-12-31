import SwiftUI
import DocmostKit

/// A top-level block's selection and its moving by long-press and drag. A list's items move one by one (`ListNodeView`,
/// `TaskListNodeView`), as the web's handle takes each item of a list.
struct BlockDragModifier: ViewModifier {
    let model: DocumentModel
    let entry: NodeEntry

    func body(content: Content) -> some View {
        if PMNode.listTypes.contains(entry.node.type) {
            content
        } else {
            content.modifier(BlockSelectionModifier(model: model, entry: entry)).modifier(BlockMoveModifier(model: model, entry: entry))
        }
    }
}

/// Shows a block selected, with a frame: by a tap, as on the web, with the block's menu over it (`BlockMenu`), or by
/// Backspace in the line after it. Blocks with a cursor have their actions in the keyboard bar while it is in them
/// (`EditorToolbar`), a formula has them in its editor and a synced block in its own menu.
struct BlockSelectionModifier: ViewModifier {
    let model: DocumentModel
    let entry: NodeEntry
    @Environment(\.isInTable) private var isInTable

    /// Selected by a tap.
    private static let selectable: Set<String> = [
        "image", "video", "drawio", "excalidraw", "pdf", "attachment", "audio", "embed", "youtube", "horizontalRule", "pageBreak",
        "subpages", "recentlyUpdated", "itemsByLabel", "linkCard", "integrationCard", "microsoftFile", "microsoftFolder", "cloudFile", "cloudFolder",
        "htmlBlock", "base",
    ]

    private var selects: Bool { model.isEditable && Self.selectable.contains(entry.node.type) }

    private var isMarked: Bool { model.markedBlockPath == entry.ref.path }

    /// The menu over the block's side: the web's sits centered over the image, video or diagram, which is as wide as it
    /// is here or narrower; over the other blocks, which have no alignment here, centered too.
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
                .environment(\.selectBlock, selects ? SelectBlockAction { model.selectBlock(entry.ref.path) } : nil)
                .environment(\.isSelectedBlock, isMarked)
                .accessibilityAddTraits(isMarked ? .isSelected : [])
                // Marked by Backspace in the empty line after it, as the web selects it: the next Backspace removes it.
                // Media, files and embeds are also marked by a tap.
                .overlay {
                    if isMarked {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2).padding(-4)
                    }
                }
                // Above the block, 8 points above the frame, as the web's: it doesn't move below at the screen's top. The
                // guide goes outside the `if`, where SwiftUI ignores it. In a table, which cuts off what is above its first
                // row, the table shows it over itself (`TableNodeView`).
                .overlay(alignment: menuAlignment) {
                    Group {
                        if selects, isMarked, !isInTable {
                            BlockMenu(model: model, entry: entry)
                        }
                    }
                    .alignmentGuide(.top) { $0[.bottom] + 12 }
                }
                // Changed only where it is this block: a box around the selected one passes that one's on.
                .transformAnchorPreference(key: SelectedInTable.self, value: .bounds) { value, bounds in
                    if selects, isMarked, isInTable { value = bounds }
                }
        } else {
            content
        }
    }
}

extension EnvironmentValues {
    /// Whether a block is in a table, which shows its menu when it is selected.
    @Entry var isInTable = false
}

/// Where the selected block of a table is, for its menu.
nonisolated struct SelectedInTable: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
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
        // By `engine`, as the selection (`BlockSelectionModifier`).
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
                .onDropCancelled { isTargeted = false }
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
