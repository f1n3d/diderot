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
        .background(.themeBar, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// What the keyboard bar, and a selected block's menu, call a block around the cursor or that block, and its actions.
struct BlockContainer {
    let id: String
    let title: LocalizedStringResource
    let icon: ImageResource
    let duplicate: LocalizedStringResource
    let delete: LocalizedStringResource
    let question: LocalizedStringResource

    init(_ type: String?) {
        switch type {
        case "blockquote":
            id = "quote"
            title = "Quote"
            icon = .Tabler.blockquote
            duplicate = "Duplicate quote"
            delete = "Delete quote"
            question = "Delete this quote?"
        case "details":
            id = "toggle"
            title = "Toggle"
            icon = .Tabler.caretRightFilled
            duplicate = "Duplicate toggle"
            delete = "Delete toggle"
            question = "Delete this toggle?"
        case "callout":
            id = "callout"
            title = "Callout"
            icon = .Tabler.infoCircle
            duplicate = "Duplicate callout"
            delete = "Delete callout"
            question = "Delete this callout?"
        case "columns":
            id = "columns"
            title = "Columns"
            icon = .Tabler.columns2
            duplicate = "Duplicate columns"
            delete = "Delete columns"
            question = "Delete these columns and their content?"
        case "table":
            id = "table"
            title = "Table"
            icon = .Tabler.table
            duplicate = "Duplicate table"
            delete = "Delete table"
            question = "Delete this table?"
        case "tabs":
            id = "tabs"
            title = "Tabs"
            icon = .Tabler.layoutNavbar
            duplicate = "Duplicate tabs"
            delete = "Delete tabs"
            question = "Delete these tabs and their content?"
        default:
            id = "list"
            title = "List"
            icon = type == "orderedList" ? .Tabler.listNumbers : type == "taskList" ? .Tabler.checkbox : .Tabler.list
            duplicate = "Duplicate list"
            delete = "Delete list"
            question = "Delete this list?"
        }
    }

    /// What the main row's trash asks before it takes a block of `type` (`DocumentModel.trashTarget`).
    static func question(deleting type: String?) -> LocalizedStringResource {
        guard let type else { return "Delete this block?" }
        if type == "transclusionSource" { return "Delete this synced block? Pages that embed it show that it no longer exists." }
        return PMNode.barContainerTypes.contains(type) ? BlockContainer(type).question : "Delete this block?"
    }
}

/// Duplicates or deletes a block around another.
private struct ContainerButtons: View {
    let model: DocumentModel
    let ref: NodeRef
    var then: () -> Void = {}

    var body: some View {
        let container = BlockContainer(ref.type)
        Button {
            Task { await model.duplicate(ref) }
            then()
        } label: {
            Label { Text(container.duplicate) } icon: { Image(systemName: "plus.square.on.square") }
        }
        Button(role: .destructive) {
            Task { await model.delete(ref) }
            then()
        } label: {
            Label { Text(container.delete) } icon: { Image(systemName: "trash") }
        }
    }
}

/// The actions of the blocks around the one at `path` that have no line for the cursor, in its menu or, for a formula, in
/// its editor, which closes with `then`. Each in a menu of its own, so that no single tap beside the block's own actions
/// deletes more than the block. A selected block has them in its own menu (`BlockMenu`).
struct ContainerActions: View {
    let model: DocumentModel
    let path: [Int]
    var then: () -> Void = {}

    var body: some View {
        ForEach(model.containersWithoutCursor(around: path), id: \.path) { ref in
            let container = BlockContainer(ref.type)
            Menu {
                ContainerButtons(model: model, ref: ref, then: then)
            } label: {
                Label { Text(container.title) } icon: { Image(container.icon) }
                    // In the editor's form a menu takes taps on its label only, not on its whole row as a button does.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
        }
    }
}

/// The menu over a selected block without a cursor (`DocumentModel.selectBlock`), as the web's: a picture's alignment
/// and alt text, an image's link, full screen (the web's "Expand"; a video's player has its own, a PDF its "Open"), a
/// diagram's and an HTML block's editor (in the web editor), a PDF converted to an attachment and an attachment embedded as a PDF or audio,
/// an embed's page, link and its change, a card's page, a file or folder at another service, a database and its link (as a
/// double tap opens them), an integration card shown as a mention or link, download (the share sheet, as the
/// full-screen view shares), an image's "Replace", duplicate and delete. Delete also where the web
/// has none (audio, attachments, an embed without a link, a divider, a page break, a card): the app has no keyboard for
/// a selected block. Without its file (an upload, a diagram never drawn) only what needs none.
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
        case "youtube": "embed"
        case "horizontalRule": "divider"
        case "pageBreak": "page-break"
        case "recentlyUpdated": "recently-updated"
        case "itemsByLabel": "pages-by-label"
        case "linkCard": "link-card"
        case "integrationCard": "integration-card"
        case "microsoftFile": "microsoft-file"
        case "microsoftFolder": "microsoft-folder"
        case "cloudFile": "cloud-file"
        case "cloudFolder": "cloud-folder"
        case "htmlBlock": "html-block"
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
        case "microsoft-file", "cloud-file": ContentParser.cloudService(entry.node)?.title ?? "Card"
        case "microsoft-folder", "cloud-folder": ContentParser.cloudService(entry.node)?.folderTitle ?? "Card"
        case "html-block": "HTML Block"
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
                        symbol(Self.icon(option), selected: selected)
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
                    symbol(.Tabler.alt, selected: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Alt Text")
                .accessibilityValue(entry.node.string("alt") ?? "")
                .accessibilityIdentifier("\(kind)-alt")
                Divider().frame(height: 18)
                if let link {
                    action(.Tabler.externalLink, "Open Link", id: "image-link") { openURL(link) }
                }
                if kind != "video" {
                    action(.Tabler.zoomIn, "Enlarge", id: "\(kind)-enlarge") {
                        let title = entry.node.string(kind == "diagram" ? "title" : "alt")
                        if let media = ViewerMedia(src: src, title: title, isDiagram: kind == "diagram") { openMedia?(media) }
                    }
                }
            }
            if kind == "diagram" || kind == "html-block" {
                action(.Tabler.edit, "Edit in Web Editor", id: "\(kind)-edit") { model.requestsWebEditor = true }
            }
            if kind == "embed" {
                embedActions
            }
            openActions
            if hasFile, kind == "pdf" {
                action(.Tabler.paperclip, "Convert to Attachment", id: "pdf-convert") { Task { await model.convertFile(ref, to: "attachment") } }
            }
            if hasFile, kind == "attachment", let type = NodeFactory.embeddedType(ofAttachment: entry.node) {
                if type == "pdf" {
                    action(.Tabler.fileTypePdf, "Embed as PDF", id: "attachment-embed-pdf") { Task { await model.convertFile(ref, to: type) } }
                } else {
                    action(.Tabler.music, "Embed as Audio", id: "attachment-embed-audio") { Task { await model.convertFile(ref, to: type) } }
                }
            }
            if hasFile, kind != "embed" {
                action(.Tabler.download, "Download", id: "\(kind)-download") { download() }
                if kind == "image" {
                    action(.Tabler.refresh, "Replace Image", id: "image-replace") { model.requestImageReplacement(of: ref) }
                }
            }
            // Not HTML: a copy shows nothing until someone gives it its own HTML in the web editor (`markingHTMLCopies`).
            if kind != "html-block" {
                action(.Tabler.copyPlus, "Duplicate", id: "\(kind)-duplicate") { Task { await model.duplicate(ref) } }
            }
            Button {
                Task { await model.delete(ref) }
            } label: {
                symbol(.Tabler.trash, selected: false).foregroundStyle(.red)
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

    /// A button for each block around this one that has no line for the cursor.
    @ViewBuilder private var containerActions: some View {
        let containers = model.containersWithoutCursor(around: ref.path)
        if !containers.isEmpty { Divider().frame(height: 18) }
        ForEach(containers, id: \.path) { around in
            let container = BlockContainer(around.type)
            Button { shownContainer = around.path } label: { symbol(container.icon, selected: false) }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(container.title))
                .accessibilityIdentifier("\(kind)-\(container.id)")
                // On the button: iOS shows the actions as a popover from the view they're attached to.
                .confirmationDialog(Text(container.title), isPresented: Binding { shownContainer == around.path } set: {
                    if !$0 { shownContainer = nil }
                }, titleVisibility: .visible) {
                    ContainerButtons(model: model, ref: around)
                }
        }
    }

    /// The web's: open the page, copy its link, and change it ("…", Edit link); one without a link only gets it. A
    /// `youtube` block, which today's web makes an embed, keeps its link: the engine sets none there.
    @ViewBuilder private var embedActions: some View {
        if let embedURL {
            action(.Tabler.externalLink, "Open", id: "embed-open") { openURL(embedURL) }
            action(.Tabler.link, "Copy Link", id: "embed-copy") {
                UIPasteboard.general.url = embedURL
                model.notice = String(localized: "Link copied")
            }
        }
        if entry.node.type == "embed" {
            action(.Tabler.pencil, hasFile ? "Change Link" : "Add Link", id: "embed-edit") {
                let provider = EmbedProvider(rawValue: entry.node.string("provider") ?? "") ?? .iframe
                model.editorSheet = .embed(.edit(ref, was: entry.node), provider: provider, link: src ?? "")
            }
        }
    }

    /// What a double tap opens: a card's page, a file or folder at another service (when the block holds one), a database.
    private var open: (() -> Void)? {
        let node = entry.node
        switch kind {
        case "link-card":
            guard let url = LinkCardView.webURL(ContentParser.linkPreview(node).url) else { return nil }
            return { openURL(url) }
        case "integration-card":
            guard let url = ContentLinkRouter.contentURL(node.string("url") ?? "") else { return nil }
            return { openURL(url) }
        case "microsoft-file", "microsoft-folder", "cloud-file", "cloud-folder":
            let links = ContentParser.cloudItems(node).compactMap(\.webURL)
            guard links.count == 1, let url = ContentLinkRouter.contentURL(links[0].absoluteString) else { return nil }
            return { openURL(url) }
        case "database":
            guard let pageId = node.string("pageId") else { return nil }
            return { navigation.open(PageSelection(pageId: pageId)) }
        default:
            return nil
        }
    }

    /// A card's, a file's or folder's at another service and a database's: open it; an integration card shown as a mention or link; a
    /// database's link, as the web's "…" copies it.
    @ViewBuilder private var openActions: some View {
        if let open {
            action(.Tabler.externalLink, kind.hasSuffix("card") ? "Open Link" : "Open", id: "\(kind)-open", perform: open)
        }
        if kind == "integration-card" {
            action(.Tabler.at, "Show as Mention", id: "integration-card-mention") { Task { await model.showIntegrationCard(ref, as: .mention) } }
            action(.Tabler.link, "Show as URL", id: "integration-card-url") { Task { await model.showIntegrationCard(ref, as: .link) } }
        }
        if kind == "database", let pageId = entry.node.string("pageId"), let server = context.baseURL {
            action(.Tabler.link, "Copy Link", id: "database-copy") {
                UIPasteboard.general.url = ContentLinkRouter.webPageURL(server: server, slugId: pageId)
                model.notice = String(localized: "Link copied")
            }
        }
    }

    private func action(_ icon: ImageResource, _ title: LocalizedStringKey, id: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) { symbol(icon, selected: false) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityIdentifier(id)
    }

    private func symbol(_ icon: ImageResource, selected: Bool) -> some View {
        EditorIcon(icon, size: 18)
            .frame(width: 30, height: 30)
            .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.clear), in: Circle())
            .foregroundStyle(selected ? AnyShapeStyle(Color.onAccent) : AnyShapeStyle(.themeInk))
            .contentShape(Circle())
    }

    private static func icon(_ align: MediaAlign) -> ImageResource {
        switch align {
        case .left: .Tabler.layoutAlignLeft
        case .center: .Tabler.layoutAlignCenter
        case .right: .Tabler.layoutAlignRight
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
