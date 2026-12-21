import SwiftUI
import DocmostKit

/// Floating capsule bar over a selected block (`BlockMenu`).
struct FloatingBlockBar<Content: View>: View {
    var verticalPadding: CGFloat = 3
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) { content }
                .padding(.horizontal, 6)
                .padding(.vertical, verticalPadding)
        }
        .background(.regularMaterial, in: Capsule())
    }
}

/// What the keyboard bar, and a selected block's menu, call a block around the cursor or that block, and its actions.
struct BlockContainer {
    let id: String
    let title: LocalizedStringResource
    let symbol: String
    let duplicate: LocalizedStringResource
    let delete: LocalizedStringResource
    let question: LocalizedStringResource

    init(_ type: String?) {
        switch type {
        case "blockquote":
            id = "quote"
            title = "Quote"
            symbol = "text.quote"
            duplicate = "Duplicate quote"
            delete = "Delete quote"
            question = "Delete this quote?"
        case "details":
            id = "toggle"
            title = "Toggle"
            symbol = "chevron.right.square"
            duplicate = "Duplicate toggle"
            delete = "Delete toggle"
            question = "Delete this toggle?"
        case "callout":
            id = "callout"
            title = "Callout"
            symbol = "info.bubble"
            duplicate = "Duplicate callout"
            delete = "Delete callout"
            question = "Delete this callout?"
        case "columns":
            id = "columns"
            title = "Columns"
            symbol = "rectangle.split.2x1"
            duplicate = "Duplicate columns"
            delete = "Delete columns"
            question = "Delete these columns and their content?"
        case "table":
            id = "table"
            title = "Table"
            symbol = "tablecells"
            duplicate = "Duplicate table"
            delete = "Delete table"
            question = "Delete this table?"
        case "tabs":
            id = "tabs"
            title = "Tabs"
            symbol = "rectangle.topthird.inset.filled"
            duplicate = "Duplicate tabs"
            delete = "Delete tabs"
            question = "Delete these tabs and their content?"
        default:
            id = "list"
            title = "List"
            symbol = type == "orderedList" ? "list.number" : type == "taskList" ? "checklist" : "list.bullet"
            duplicate = "Duplicate list"
            delete = "Delete list"
            question = "Delete this list?"
        }
    }
}

/// The menu over a selected block without a cursor (`DocumentModel.selectBlock`), as the web's: a picture's alignment
/// and alt text, an image's link, full screen (the web's "Expand"; a video's player has its own, a PDF its "Open"), a
/// diagram's editor (in the web editor), a PDF converted to an attachment and an attachment embedded as a PDF or audio,
/// an embed's page, link and its change, a card's page, a SharePoint file or folder, a database and its link (as a
/// double tap opens them), an integration card shown as a mention or link, download (the share sheet, as the
/// full-screen view shares), an image's "Replace" and delete; and duplicate, which the "…" had. Delete also where the web
/// has none (audio, attachments, an embed without a link, a divider, a page break, a card): the app has no keyboard for
/// a selected block. Without its file (an upload, a diagram never drawn) only what needs none. Its symbols are SF
/// Symbols close to the web's Tabler icons.
struct BlockMenu: View {
    let model: DocumentModel
    let entry: NodeEntry
    @Environment(\.renderContext) private var context
    @Environment(\.openURL) private var openURL
    @Environment(\.openMedia) private var openMedia
    @Environment(ReaderNavigation.self) private var navigation
    /// The alt text being written, apart from the alert's state: whether the alert closes before "Save" runs is iOS's.
    @State private var altText = ""
    @State private var editsAltText = false
    /// The block around this one whose actions show (`containerActions`).
    @State private var shownContainer: [Int]?

    /// As long as the web's field takes it.
    static let altTextLimit = 300

    /// Alt text as the web saves it: without backslashes, brackets and exclamation marks, its runs of spaces and line
    /// breaks one space, trimmed; nil when nothing is left.
    static func cleanAltText(_ text: String) -> String? {
        let words = text.filter { !"\\[]!".contains($0) }.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// By path and type: the engine changes nothing where another block took the image's place.
    private var ref: NodeRef { entry.ref }
    /// The file, or an embed's page: an attachment keeps its file in `url`.
    private var src: String? { entry.node.string(entry.node.type == "attachment" ? "url" : "src") }
    private var hasFile: Bool { !(src ?? "").isEmpty }
    /// The word in its buttons' identifiers.
    private var kind: String {
        switch entry.node.type {
        case "drawio", "excalidraw": "diagram"
        case "video", "pdf", "attachment", "audio", "embed", "subpages": entry.node.type
        case "horizontalRule": "divider"
        case "pageBreak": "page-break"
        case "recentlyUpdated": "recently-updated"
        case "itemsByLabel": "pages-by-label"
        case "linkCard": "link-card"
        case "integrationCard": "integration-card"
        case "microsoftFile": "microsoft-file"
        case "microsoftFolder": "microsoft-folder"
        case "base": "database"
        default: "image"
        }
    }
    private var label: LocalizedStringKey {
        switch kind {
        case "video": "Video"
        case "diagram": "Diagram"
        case "pdf": "PDF"
        case "attachment": "Attachment"
        case "audio": "Audio"
        case "embed": "Embed"
        case "divider": "Divider"
        case "page-break": "Page break"
        case "subpages": "Subpages"
        case "recently-updated": "Recently Updated"
        case "pages-by-label": "Pages by Label"
        case "link-card", "integration-card": "Card"
        case "microsoft-file": "SharePoint"
        case "microsoft-folder": "SharePoint Folder"
        case "database": "Database"
        default: "Image"
        }
    }
    /// Images, videos and diagrams, which the web aligns and describes.
    private var isPicture: Bool { ["image", "video", "diagram"].contains(kind) }
    /// An embed's page, which the browser opens.
    private var embedURL: URL? { kind == "embed" ? src.flatMap(ContentLinkRouter.contentURL) : nil }
    private var align: MediaAlign { entry.node.string("align").flatMap(MediaAlign.init(rawValue:)) ?? .center }
    private var link: URL? {
        entry.node.string("href").flatMap { $0.isEmpty ? nil : ContentLinkRouter.url(for: $0, baseURL: context.baseURL) }
    }

    var body: some View {
        // As wide as its buttons where they fit, otherwise across the image, scrolling.
        ViewThatFits(in: .horizontal) {
            bar.fixedSize()
            bar
        }
        .alert("Alt Text", isPresented: $editsAltText) {
            TextField("Add a description", text: Binding { altText } set: { altText = String($0.prefix(Self.altTextLimit)) })
            Button("Save") {
                let alt = Self.cleanAltText(altText).map(JSONValue.string) ?? .null
                Task { await model.setAttributes(of: ref, ["alt": alt]) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Describe this for accessibility.")
        }
    }

    private var bar: some View {
        FloatingBlockBar {
            if hasFile, isPicture {
                ForEach([MediaAlign.left, .center, .right], id: \.self) { option in
                    let selected = option == align
                    Button {
                        Task { await model.setAttributes(of: ref, ["align": .string(option.rawValue)]) }
                    } label: {
                        symbol(Self.symbol(option), selected: selected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Self.title(option))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("\(kind)-align-\(option.rawValue)")
                }
                Divider().frame(height: 18)
                Button {
                    altText = entry.node.string("alt") ?? ""
                    editsAltText = true
                } label: {
                    Text(verbatim: "ALT")
                        .font(.caption2.weight(.bold))
                        .frame(width: 30, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Alt Text")
                .accessibilityValue(entry.node.string("alt") ?? "")
                .accessibilityIdentifier("\(kind)-alt")
                Divider().frame(height: 18)
                if let link {
                    action("arrow.up.right.square", "Open Link", id: "image-link") { openURL(link) }
                }
                if kind != "video" {
                    action("plus.magnifyingglass", "Enlarge", id: "\(kind)-enlarge") {
                        let title = entry.node.string(kind == "diagram" ? "title" : "alt")
                        if let media = ViewerMedia(src: src, title: title, isDiagram: kind == "diagram") { openMedia?(media) }
                    }
                }
            }
            if kind == "diagram" {
                action("pencil", "Edit in Web Editor", id: "diagram-edit") { model.requestsWebEditor = true }
            }
            if kind == "embed" {
                embedActions
            }
            openActions
            if hasFile, kind == "pdf" {
                action("paperclip", "Convert to Attachment", id: "pdf-convert") { Task { await model.convertFile(ref, to: "attachment") } }
            }
            if hasFile, kind == "attachment", let type = NodeFactory.embeddedType(ofAttachment: entry.node) {
                if type == "pdf" {
                    action("doc.richtext", "Embed as PDF", id: "attachment-embed-pdf") { Task { await model.convertFile(ref, to: type) } }
                } else {
                    action("waveform", "Embed as Audio", id: "attachment-embed-audio") { Task { await model.convertFile(ref, to: type) } }
                }
            }
            if hasFile, kind != "embed" {
                action("square.and.arrow.down", "Download", id: "\(kind)-download") { download() }
                if kind == "image" {
                    action("arrow.triangle.2.circlepath", "Replace Image", id: "image-replace") { model.requestImageReplacement(of: ref) }
                }
            }
            action("plus.square.on.square", "Duplicate", id: "\(kind)-duplicate") { Task { await model.duplicate(ref) } }
            Button {
                Task { await model.delete(ref) }
            } label: {
                symbol("trash", selected: false).foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Delete")
            .accessibilityIdentifier("\(kind)-delete")
            containerActions
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("\(kind)-menu")
    }

    /// The actions of the blocks around this one that have no line for the cursor, such as columns with only images: the
    /// keyboard bar has them for the others (`EditorToolbar`).
    @ViewBuilder private var containerActions: some View {
        let containers = model.containers(around: ref.path).filter { model.node(at: $0.path)?.holdsCursor == false }
        if !containers.isEmpty { Divider().frame(height: 18) }
        ForEach(containers, id: \.path) { around in
            let container = BlockContainer(around.type)
            Button { shownContainer = around.path } label: { symbol(container.symbol, selected: false) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(container.title))
                .accessibilityIdentifier("\(kind)-\(container.id)")
                // On the button: iOS shows the actions as a popover from the view they're attached to.
                .confirmationDialog(Text(container.title), isPresented: Binding { shownContainer == around.path } set: {
                    if !$0 { shownContainer = nil }
                }, titleVisibility: .visible) {
                    Button { Task { await model.duplicate(around) } } label: { Text(container.duplicate) }
                    Button(role: .destructive) { Task { await model.delete(around) } } label: { Text(container.delete) }
                }
        }
    }

    /// The web's: open the page, copy its link, and change it ("…", Edit link); one without a link only gets it.
    @ViewBuilder private var embedActions: some View {
        if let embedURL {
            action("arrow.up.right.square", "Open", id: "embed-open") { openURL(embedURL) }
            action("link", "Copy Link", id: "embed-copy") {
                UIPasteboard.general.url = embedURL
                model.notice = String(localized: "Link copied")
            }
        }
        let editLink = {
            let provider = EmbedProvider(rawValue: entry.node.string("provider") ?? "") ?? .iframe
            model.editorSheet = .embed(.edit(ref), provider: provider, link: src ?? "")
        }
        if hasFile {
            action("pencil", "Change Link", id: "embed-edit", perform: editLink)
        } else {
            action("pencil", "Add Link", id: "embed-edit", perform: editLink)
        }
    }

    /// What a double tap opens: a card's page, a SharePoint file or folder (when the block holds one), a database.
    private var open: (() -> Void)? {
        let node = entry.node
        switch kind {
        case "link-card":
            guard let url = LinkCardView.webURL(ContentParser.linkPreview(node).url) else { return nil }
            return { openURL(url) }
        case "integration-card":
            guard let url = ContentLinkRouter.contentURL(node.string("url") ?? "") else { return nil }
            return { openURL(url) }
        case "microsoft-file", "microsoft-folder":
            let links = (kind == "microsoft-folder" ? [node.string("webUrl")] : (node.attr("items")?.arrayValue ?? []).map { $0["webUrl"]?.stringValue })
                .compactMap { MicrosoftItem(name: "", webUrl: $0).webURL }
            guard links.count == 1, let url = ContentLinkRouter.contentURL(links[0].absoluteString) else { return nil }
            return { openURL(url) }
        case "database":
            guard let pageId = node.string("pageId") else { return nil }
            return { navigation.open(PageSelection(pageId: pageId)) }
        default:
            return nil
        }
    }

    /// A card's, a SharePoint block's and a database's: open it; an integration card shown as a mention or link, as its
    /// "…" did; a database's link, as the web's "…" copies it.
    @ViewBuilder private var openActions: some View {
        if let open {
            action("arrow.up.right.square", kind.hasSuffix("card") ? "Open Link" : "Open", id: "\(kind)-open", perform: open)
        }
        if kind == "integration-card" {
            action("at", "Show as Mention", id: "integration-card-mention") { Task { await model.showIntegrationCard(ref, as: .mention) } }
            action("link", "Show as URL", id: "integration-card-url") { Task { await model.showIntegrationCard(ref, as: .link) } }
        }
        if kind == "database", let pageId = entry.node.string("pageId"), let server = context.baseURL {
            action("link", "Copy Link", id: "database-copy") {
                UIPasteboard.general.url = ContentLinkRouter.webPageURL(server: server, slugId: pageId)
                model.notice = String(localized: "Link copied")
            }
        }
    }

    private func action(_ systemImage: String, _ title: LocalizedStringKey, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { symbol(systemImage, selected: false) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
    }

    private func symbol(_ name: String, selected: Bool) -> some View {
        Image(systemName: name)
            .font(.caption.weight(.medium))
            .frame(width: 30, height: 30)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.clear, in: Circle())
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .contentShape(Circle())
    }

    private static func symbol(_ align: MediaAlign) -> String {
        switch align {
        case .left: "align.horizontal.left"
        case .center: "align.horizontal.center"
        case .right: "align.horizontal.right"
        }
    }

    private static func title(_ align: MediaAlign) -> LocalizedStringKey {
        switch align {
        case .left: "Align Left"
        case .center: "Align Center"
        case .right: "Align Right"
        }
    }

    /// The file as the web downloads it, under its name, for the page's share sheet (Save Image, Save to Files …): also a
    /// large one or one from another server, which the page loads only after a tap.
    private func download() {
        guard let url = context.mediaURL(src), let loader = context.mediaLoader, let server = context.baseURL else { return }
        Task {
            do {
                let source = try await loader.file(for: url)
                let folder = TempFile.folder(for: url), name = url.lastPathComponent
                model.sharedFile = try await Task.detached { try TempFile.copy(source, server: server, folder: folder, name: name) }.value
            } catch {
                model.notice = String(localized: "Not downloaded: \(error.userMessage)")
            }
        }
    }
}

extension EnvironmentValues {
    /// The page shows the block's "…" (`BlockActionsButton`) at its top right, over the block.
    @Entry var showsBlockActions = false
}

extension View {
    /// Keeps text inside a block clear of the block's "…" at its top right, where the page shows one. `inset`: room
    /// the block already has there (a callout's padding); `applies`: whether this part sits at the top right.
    func clearOfBlockActions(inset: CGFloat = 0, applies: Bool = true) -> some View {
        modifier(ClearOfBlockActions(inset: inset, applies: applies))
    }
}

private struct ClearOfBlockActions: ViewModifier {
    let inset: CGFloat
    let applies: Bool
    @Environment(\.showsBlockActions) private var showsBlockActions
    /// The button's width: a `.title3` symbol with 6 points on each side, growing with the text size as it does.
    @ScaledMetric(relativeTo: .title3) private var buttonWidth: CGFloat = 34

    func body(content: Content) -> some View {
        content
            .padding(.trailing, showsBlockActions && applies ? max(buttonWidth - inset, 0) : 0)
            // Blocks inside have a button of their own, or none.
            .environment(\.showsBlockActions, false)
    }
}

/// The "…" that opens a block's actions.
struct BlockActionsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "ellipsis.circle.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.title3)
                .foregroundStyle(.secondary)
                .padding(6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Block actions")
        .accessibilityIdentifier("block-actions")
    }
}
