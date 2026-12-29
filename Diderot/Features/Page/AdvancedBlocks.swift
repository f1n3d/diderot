import SwiftUI
import DocmostKit

extension EnvironmentValues {
    /// Font for paragraphs below, e.g. smaller in footnotes; `nil` = body text.
    @Entry var paragraphFont: Font?
}

// MARK: - Footnotes

/// Page-end footnotes, editable as on the web; the engine adds and removes them with their references.
struct FootnotesNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 4)
            ForEach(NodeEntry.entries(node.children, parentPath: ref.path)) { footnote in
                let index = footnote.ref.path.last ?? 0
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 22, alignment: .trailing)
                    NodeListView(model: model, nodes: footnote.node.children, parentPath: footnote.ref.path, spacing: 4)
                        .environment(\.paragraphFont, .footnote)
                }
                // Same anchor as the reader (`ContentParser`), so footnote links scroll here.
                .id(footnote.node.string("id") ?? "p\(ref.path.map(String.init).joined(separator: ".")).\(index)")
            }
        }
    }
}

// MARK: - Columns

/// Columns as on the web: side by side at regular width (split by `layout` or the columns' `width`), stacked when
/// narrow (Notion does too). With the cursor inside, a frame appears around each.
struct ColumnsNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var isActive: Bool { model.activeAncestorPath(ofType: "columns") == ref.path }
    private var sideBySide: Bool { sizeClass == .regular }

    var body: some View {
        let columns = NodeEntry.entries(node.children, parentPath: ref.path)
        // One AnyLayout for both widths, so a size-class change (rotation, iPad window) keeps content and cursor.
        let layout = sideBySide ? AnyLayout(WeightedColumnsLayout(weights: weights, spacing: 20)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
        layout {
            ForEach(columns) { column(for: $0, count: columns.count) }
        }
        // Room for the first column's legend, which reached into the block above.
        .padding(.top, isActive && !sideBySide ? 8 : 0)
    }

    private func column(for entry: NodeEntry, count: Int) -> some View {
        let index = entry.ref.path.last ?? 0
        return NodeListView(model: model, nodes: entry.node.children, parentPath: entry.ref.path)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .overlay {
                if isActive {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.themeLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .padding(-6)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if isActive, !sideBySide {
                    Text("Column \(index + 1) of \(count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .background(Color(.systemBackground))
                        .offset(x: 6, y: -14)
                        .allowsHitTesting(false)
                }
            }
    }

    private var weights: [CGFloat] { ContentParser.columnWeights(of: node).map { CGFloat($0) } }
}

// MARK: - Synced blocks

/// Synced block source: editable in place, with the web's menu (copy to paste elsewhere, usage, unsync, delete).
struct SyncedBlockNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @State private var showsUsage = false
    @State private var confirmsDelete = false

    private var transclusionId: String? { node.string("id") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text("Synced block")
                Spacer(minLength: 0)
                if model.isEditable {
                    Menu {
                        Button("Copy Synced Block", systemImage: "doc.on.doc") { copy() }
                            .disabled(transclusionId == nil)
                        Button("Pages Using It", systemImage: "doc.text.magnifyingglass") { showsUsage = true }
                            .disabled(transclusionId == nil)
                        Divider()
                        Button("Unsync", systemImage: "link.badge.plus") {
                            Task { await model.unsyncSource(ref) }
                        }
                        Button("Delete Synced Block", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                        Section { ContainerActions(model: model, path: ref.path) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Synced block actions")
                    .accessibilityIdentifier("synced-block-menu")
                    // On the menu: iOS shows the confirmation as a popover from the view it's attached to.
                    .confirmationDialog("Delete this synced block? Pages that embed it show that it no longer exists.", isPresented: $confirmsDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            model.deactivate()
                            Task { await model.delete(ref) }
                        }
                    }
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            NodeListView(model: model, nodes: node.children, parentPath: ref.path)
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.5))
        .linkSheet(isPresented: $showsUsage) {
            if let transclusionId {
                SyncedBlockUsageSheet(sourcePageId: model.page.id, transclusionId: transclusionId, currentPageId: model.page.id)
            }
        }
    }

    private func copy() {
        guard let transclusionId else { return }
        SyncedBlockClipboard.copy(.init(sourcePageId: model.page.id, transclusionId: transclusionId), text: node.plainText)
        model.notice = String(localized: "Copied. Paste on any page to embed this synced block.")
    }
}

/// Synced block embedded from another page: read-only (edits happen in the source), with the web's actions.
struct SyncedReferenceNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.renderContext) private var context
    @Environment(\.blockValues) private var blockValues
    @Environment(ReaderNavigation.self) private var navigation
    @State private var refreshToken = 0
    @State private var showsUsage = false
    @State private var isUnsyncing = false

    private var sourcePageId: String? { node.string("sourcePageId") }
    private var transclusionId: String? { node.string("transclusionId") }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.2.circlepath")
                Text("Synced block")
                Spacer(minLength: 0)
                if isUnsyncing { ProgressView().controlSize(.small) }
                if model.isEditable {
                    Menu {
                        if let sourcePageId {
                            Button("Edit Original", systemImage: "pencil") { navigation.open(PageSelection(pageId: sourcePageId)) }
                        }
                        Button("Refresh", systemImage: "arrow.clockwise") {
                            let reference = TransclusionReferenceView.reference(sourcePageId, transclusionId)
                            blockValues?.forget(TransclusionReferenceView.Answer.self, for: reference)
                            refreshToken += 1
                        }
                        Button("Copy Synced Block", systemImage: "doc.on.doc") { copy() }
                        Button("Pages Using It", systemImage: "doc.text.magnifyingglass") { showsUsage = true }
                        Divider()
                        Button("Unsync", systemImage: "link.badge.plus") { Task { await unsync() } }
                            .disabled(isUnsyncing)
                        Button("Remove from Page", systemImage: "trash", role: .destructive) {
                            model.deactivate()
                            Task { await model.delete(ref) }
                        }
                        .disabled(isUnsyncing)
                        Section { ContainerActions(model: model, path: ref.path) }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .padding(4)
                            .contentShape(Rectangle())
                    }
                    .disabled(sourcePageId == nil || transclusionId == nil)
                    .accessibilityLabel("Synced block actions")
                    .accessibilityIdentifier("synced-reference-menu")
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            TransclusionReferenceView(sourcePageId: sourcePageId, transclusionId: transclusionId, refreshToken: refreshToken, showsIcon: false)
        }
        .padding(12)
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor.opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3])))
        .linkSheet(isPresented: $showsUsage) {
            if let sourcePageId, let transclusionId {
                SyncedBlockUsageSheet(sourcePageId: sourcePageId, transclusionId: transclusionId, currentPageId: model.page.id)
            }
        }
    }

    private func copy() {
        guard let sourcePageId, let transclusionId else { return }
        SyncedBlockClipboard.copy(.init(sourcePageId: sourcePageId, transclusionId: transclusionId), text: nil)
        model.notice = String(localized: "Copied. Paste on any page to embed this synced block.")
    }

    /// Web parity: the server copies the attachments and returns the content that replaces the reference.
    private func unsync() async {
        guard context.canRequest, let sourcePageId, let transclusionId else { return }
        isUnsyncing = true
        defer { isUnsyncing = false }
        do {
            let result = try await context.send(Endpoints.Transclusions.unsyncReference(
                referencePageId: model.page.id, sourcePageId: sourcePageId, transclusionId: transclusionId
            ))
            let nodes = result.nodes
            await model.unsyncReference(node, at: ref, content: nodes.isEmpty ? [PMNode(type: "paragraph")] : nodes)
        } catch {
            model.notice = error.userMessage
        }
    }
}

/// Pages using a synced block (source and embeds), as on the web.
struct SyncedBlockUsageSheet: View {
    let sourcePageId: String
    let transclusionId: String
    let currentPageId: String
    @Environment(\.renderContext) private var context
    @Environment(ReaderNavigation.self) private var navigation
    @Environment(\.dismiss) private var dismiss
    @State private var references = RemoteValue<TransclusionReferences>()

    var body: some View {
        NavigationStack {
            ThemedList {
                switch references.state {
                case .idle, .loading:
                    ProgressView().frame(maxWidth: .infinity)
                case .failed(let error):
                    Text(error.userMessage).foregroundStyle(.secondary)
                case .loaded(let usage):
                    if let source = usage.source {
                        Section("Original") { row(source) }
                    }
                    Section("Synced to") {
                        if usage.references.isEmpty {
                            Text("Not embedded on other pages yet.").foregroundStyle(.secondary)
                        }
                        ForEach(usage.references) { row($0) }
                    }
                }
            }
            .navigationTitle("Pages Using It")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await load() }
        }
        .partSheet()
    }

    private func row(_ page: PageRef) -> some View {
        Button {
            dismiss()
            if page.id != currentPageId { navigation.open(PageSelection(pageId: page.id, title: page.title)) }
        } label: {
            HStack(spacing: 8) {
                PageIconView(icon: page.icon, size: 18)
                Text(page.displayTitle).foregroundStyle(Color.primary)
                Spacer(minLength: 0)
                if page.id == currentPageId {
                    Text("This page").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func load() async {
        guard context.canRequest else { return }
        await references.load {
            try await context.send(Endpoints.Transclusions.references(sourcePageId: sourcePageId, transclusionId: transclusionId))
        }
    }
}

// MARK: - Diagrams, math, embeds

/// Draw.io or Excalidraw: an image once drawn. An empty one (inserted in the app) is drawn in the web editor: after a
/// double tap, as the web's double click, or from its menu, which a tap shows (`BlockMenu`), as the web selects it.
struct DiagramNodeView: View {
    let model: DocumentModel
    let node: PMNode
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        if (node.string("src") ?? "").isEmpty {
            let card = PlaceholderCard(
                icon: node.type == "drawio" ? "pencil.and.outline" : "scribble.variable",
                title: node.type == "drawio" ? String(localized: "Draw.io diagram") : String(localized: "Excalidraw drawing"),
                detail: model.isEditable ? String(localized: "Double-tap to draw it in the web editor.") : String(localized: "Empty diagram")
            )
            if let selectBlock {
                card
                    .selectsBlock(selectBlock, hint: Text("Shows the diagram's actions"), open: Text("Edit in Web Editor"), draw)
                    .accessibilityIdentifier("diagram-placeholder")
            } else {
                card.accessibilityIdentifier("diagram-placeholder")
            }
        } else {
            ReaderNodeView(node: node)
        }
    }

    private func draw() {
        model.deactivate()
        model.requestsWebEditor = true
    }
}

/// Math block: rendered as in the reader; tap to edit.
struct MathBlockNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef

    var body: some View {
        let latex = node.string("text") ?? ""
        Group {
            if latex.isEmpty {
                PlaceholderCard(icon: "x.squareroot", title: String(localized: "Math block"), detail: String(localized: "Empty equation"))
            } else {
                MathBlockView(latex: latex)
            }
        }
        // Above the WebView, which would otherwise take the taps.
        .overlay {
            if model.isEditable {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.deactivate()
                        model.editorSheet = .mathBlock(.edit(ref, was: node), latex: latex)
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(Text("Edit equation"))
                    .accessibilityIdentifier("math-block")
            }
        }
    }
}

/// Embed: the reader's card (tap opens the browser). Without a link (created on the web, never filled in), tap opens
/// the link sheet.
struct EmbedNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        let provider = EmbedProvider(rawValue: node.string("provider") ?? "") ?? .iframe
        if (node.string("src") ?? "").isEmpty, model.isEditable {
            let card = PlaceholderCard(icon: provider.symbol, title: String(localized: "Embed \(provider.name)"),
                                       detail: String(localized: "Double-tap to add the link."))
            // A tap selects it, its menu adds the link or deletes it: on the web only the keyboard deletes one without a
            // link. A double tap asks for the link, as the web's tap does.
            if let selectBlock {
                card
                    .selectsBlock(selectBlock, hint: Text("Shows the embed's actions"), open: Text("Add Link")) { addLink(provider) }
                    .accessibilityIdentifier("embed-placeholder")
            } else {
                card.accessibilityIdentifier("embed-placeholder")
            }
        } else {
            ReaderNodeView(node: node)
        }
    }

    private func addLink(_ provider: EmbedProvider) {
        model.deactivate()
        model.editorSheet = .embed(.edit(ref, was: node), provider: provider, link: "")
    }
}

/// Sub-pages while editing: on Docmost 0.97 and newer the block's sort order can be changed, as on the web.
struct SubpagesNodeView: View {
    let model: DocumentModel
    let node: PMNode
    let ref: NodeRef

    var body: some View {
        let model = model, ref = ref
        SubpagesBlockView(
            sortBy: node.string("sortBy").flatMap(SubpagesSort.init(rawValue:)) ?? .manual,
            heading: (node.string("heading") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            hidesHeading: node.bool("hideHeading") ?? false,
            sort: model.isEditable && model.dependencies.hasDocmost097Features ? { order in
                Task { await model.setAttributes(of: ref, ["sortBy": .string(order.rawValue)]) }
            } : nil
        )
    }
}

extension SubpagesSort {
    var title: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .titleAscending: String(localized: "A–Z")
        case .recent: String(localized: "Recent")
        }
    }
}
