import Foundation

/// ProseMirror tree → `ContentDocument`, adding the schema defaults (`collaboration.util.ts`) stored attributes lack.
public enum ContentParser {
    public static func parse(_ root: PMNode) -> ContentDocument {
        var state = State()
        var blocks: [Block] = []
        var footnotes: [Footnote] = []
        for (index, child) in root.children.enumerated() {
            if child.type == "footnotes" {
                footnotes = parseFootnotes(child, path: "\(index)", state: &state)
            } else {
                blocks.append(parseBlock(child, path: "\(index)", state: &state))
            }
        }
        return ContentDocument(blocks: blocks, footnotes: footnotes, anchors: state.anchors)
    }

    private struct State {
        var anchors: [String: String] = [:]
    }

    /// The deepest a block shows, counted in nodes below the document as `path` counts them. Pages have up to 8 levels
    /// (lists in lists), the engine's JSON up to about 250 (JSONDecoder's limit; `JSONValue` decodes 50). The parser and
    /// the block views go a level deeper in the stack per level, and ran out of it (code review R35). Deeper content shows
    /// as `.tooDeep`; the page keeps it.
    public static let maxDepth = 32

    private static let inlineTypes: Set<String> = [
        "text", "hardBreak", "mention", "mathInline", "status", "footnoteReference", "integrationMention", "date",
        "templatePlaceholder", "templateVariable", "linkMention", "sectionAnchor",
    ]

    // MARK: - Blocks

    private static func parseBlock(_ node: PMNode, path: String, state: inout State) -> Block {
        let id = node.string("id") ?? "p\(path)"
        if path.utf8.count(where: { $0 == UInt8(ascii: ".") }) >= maxDepth {
            return Block(id: id, kind: .tooDeep)
        }
        func children() -> [Block] {
            parseBlocks(node.children, path: path, state: &state)
        }

        switch node.type {
        case "paragraph":
            return Block(id: id, kind: .paragraph(textBlock(node)))

        case "heading":
            let level = min(max(node.int("level") ?? 1, 1), 6)
            if let anchor = node.string("id") {
                state.anchors[anchor] = id
            }
            return Block(id: id, kind: .heading(level: level, textBlock(node)))

        case "blockquote":
            return Block(id: id, kind: .blockquote(children()))

        case "bulletList":
            return Block(id: id, kind: .bulletList(listItems(node, path: path, start: nil, state: &state)))

        case "orderedList":
            return Block(id: id, kind: .orderedList(listItems(node, path: path, start: listStart(of: node), state: &state)))

        case "taskList":
            let items = node.children.enumerated().map { index, item -> TaskItem in
                let itemPath = "\(path).\(index)"
                let blocks = parseBlocks(item.children, path: itemPath, state: &state)
                return TaskItem(id: item.string("id") ?? "p\(itemPath)", checked: item.bool("checked") ?? false, blocks: blocks)
            }
            return Block(id: id, kind: .taskList(items))

        case "codeBlock":
            let language = node.string("language").flatMap { $0.isEmpty ? nil : $0 }
            return Block(id: id, kind: .codeBlock(language: language, code: node.plainText))

        case "horizontalRule":
            return Block(id: id, kind: .horizontalRule)

        case "callout":
            let kind = node.string("type").flatMap(CalloutKind.init(rawValue:)) ?? .info
            let icon = node.string("icon").flatMap { $0.isEmpty ? nil : $0 }
            return Block(id: id, kind: .callout(kind: kind, icon: icon, children()))

        case "details":
            var summary: [Inline] = []
            var content: [Block] = []
            for (index, child) in node.children.enumerated() {
                switch child.type {
                case "detailsSummary": summary = inlines(of: child)
                case "detailsContent": content = parseBlocks(child.children, path: "\(path).\(index)", state: &state)
                default: content.append(parseBlock(child, path: "\(path).\(index)", state: &state))
                }
            }
            return Block(id: id, kind: .details(open: node.bool("open") ?? false, summary: summary, content))

        case "image":
            // Only a ratio between 1:20 and 20:1 sizes the placeholder: 0, a negative or a tiny one (crafted content)
            // can't size it.
            let ratio = node.double("aspectRatio").flatMap { (0.05...20).contains($0) ? $0 : nil }
            return Block(id: id, kind: .image(ImageBlock(
                src: node.string("src"), alt: node.string("alt"), width: Length(json: node.attr("width")),
                aspectRatio: ratio, align: node.string("align").flatMap(MediaAlign.init(rawValue:)) ?? .center,
                href: node.string("href").flatMap { $0.isEmpty ? nil : $0 }
            )))

        case "table":
            return Block(id: id, kind: .table(table(node, path: path, state: &state)))

        case "columns":
            let columns = node.children.enumerated().map { index, column in
                parseBlocks(column.children, path: "\(path).\(index)", state: &state)
            }
            return Block(id: id, kind: .columns(columns, weights: columnWeights(of: node)))

        case "mathBlock":
            return Block(id: id, kind: .mathBlock(node.string("text") ?? node.plainText))

        case "subpages":
            return Block(id: id, kind: .subpages(sortBy: node.string("sortBy").flatMap(SubpagesSort.init(rawValue:)) ?? .manual,
                                                 heading: (node.string("heading") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                                 hidesHeading: node.bool("hideHeading") ?? false))

        case "tabs":
            var seen: Set<String> = []
            let tabs = node.children.enumerated().filter { $0.element.type == "tab" }.map { index, tab -> TabItem in
                let tabPath = "\(path).\(index)"
                let label = tab.children.first { $0.type == "tabLabel" }
                let panel = tab.children.first { $0.type == "tabPanel" }
                let blocks = panel.map { parseBlocks($0.children, path: "\(tabPath).1", state: &state) } ?? []
                var tabId = tab.string("id") ?? ""
                if tabId.isEmpty || seen.contains(tabId) { tabId = "t\(tabPath)" }
                seen.insert(tabId)
                return TabItem(id: tabId, label: label?.plainText ?? "", blocks: blocks)
            }
            return Block(id: id, kind: .tabs(tabs))

        case "integrationCard":
            return Block(id: id, kind: .integrationCard(integrationLink(node)))

        // Docmost 0.98.1's preview of a web page, with what the server read from it.
        case "linkCard":
            return Block(id: id, kind: .linkCard(linkPreview(node)))

        case "recentlyUpdated":
            let query = RecentlyUpdatedQuery(
                limit: limit(node, default: 15, max: 200), scope: scope(node), spaceIds: strings(node, "spaceIds"),
                excludeSpaceIds: strings(node, "excludeSpaceIds"), labels: strings(node, "labels"),
                excludeLabels: strings(node, "excludeLabels"), match: node.string("match").flatMap(LabelMatch.init(rawValue:)) ?? .any
            )
            return Block(id: id, kind: .recentlyUpdated(query, hidesHeading: node.bool("hideHeading") ?? false))

        case "itemsByLabel":
            let query = PagesByLabelQuery(
                labels: strings(node, "labels"), match: node.string("match").flatMap(LabelMatch.init(rawValue:)) ?? .any,
                excludeLabels: strings(node, "excludeLabels"), scope: scope(node), spaceIds: strings(node, "spaceIds"),
                sortBy: node.string("sortBy").flatMap(PagesByLabelQuery.Sort.init(rawValue:)) ?? .title,
                ascending: node.string("sortDirection") != "desc", limit: limit(node, default: 15, max: 500),
                excludesCurrentPage: node.bool("excludeCurrentPage") ?? false,
                heading: (node.string("heading") ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                showsLabels: node.bool("showLabels") ?? false, showsSpace: node.bool("showSpace") ?? false
            )
            return Block(id: id, kind: .pagesByLabel(query))

        case "microsoftFile", "microsoftFolder", "cloudFile", "cloudFolder":
            guard let service = cloudService(node) else { return Block(id: id, kind: .unknown(type: node.type, [])) }
            let items = cloudItems(node)
            if node.type.hasSuffix("Folder"), let folder = items.first { return Block(id: id, kind: .cloudFolder(folder)) }
            return Block(id: id, kind: .cloudFiles(items, service))

        case "htmlBlock":
            return Block(id: id, kind: .htmlBlock)

        case "transclusionSource":
            if let anchor = node.string("id") {
                state.anchors[anchor] = id
            }
            return Block(id: id, kind: .transclusionSource(children()))

        case "transclusionReference":
            return Block(id: id, kind: .transclusionReference(
                sourcePageId: node.string("sourcePageId"), transclusionId: node.string("transclusionId")
            ))

        case "base":
            return Block(id: id, kind: .base(pageId: node.string("pageId")))

        case "pageBreak":
            return Block(id: id, kind: .pageBreak)

        default:
            // Media kinds by `MediaBlock.Kind`, so a new kind can't be listed here and missing there.
            if let kind = MediaBlock.Kind(rawValue: node.type) {
                let src = node.string("src") ?? node.string("url")
                // An upload names its file in the placeholder (an attachment in `name`); the web drops the placeholder
                // when it sets the file.
                let placeholder = node.attr("placeholder")?.objectValue
                let isUploading = placeholder != nil && (src ?? "").isEmpty
                let name = node.string("name") ?? node.string("title") ?? (isUploading ? placeholder?["name"]?.stringValue : nil)
                return Block(id: id, kind: .media(MediaBlock(
                    kind: kind, src: src, attachmentId: node.string("attachmentId"), name: name, size: node.int("size"),
                    provider: node.string("provider"), isUploading: isUploading, width: Length(json: node.attr("width")),
                    align: node.string("align").flatMap(MediaAlign.init(rawValue:)) ?? .center,
                    alt: node.string("alt").flatMap { $0.isEmpty ? nil : $0 }
                )))
            }
            // Unknown container: keep the children (like the server); pure text content becomes a paragraph.
            if !node.children.isEmpty, node.children.allSatisfy({ inlineTypes.contains($0.type) }) {
                return Block(id: id, kind: .unknown(type: node.type, [
                    Block(id: "\(id).text", kind: .paragraph(textBlock(node)))
                ]))
            }
            return Block(id: id, kind: .unknown(type: node.type, children()))
        }
    }

    private static func parseBlocks(_ nodes: [PMNode], path: String, state: inout State) -> [Block] {
        var blocks: [Block] = []
        for (index, node) in nodes.enumerated() {
            if inlineTypes.contains(node.type) {
                // Loose inline content at block position (e.g. text directly in a listItem) → paragraph.
                blocks.append(Block(id: "p\(path).\(index)", kind: .paragraph(TextBlock(inlines: inlines(of: PMNode(type: "paragraph", content: [node]))))))
            } else {
                blocks.append(parseBlock(node, path: "\(path).\(index)", state: &state))
            }
        }
        return blocks
    }

    /// An ordered list's first number. Browsers count lists in 32 bits and ignore a larger `start`; the range also keeps
    /// `start + index` from overflowing (a crafted start near `Int.max` trapped).
    public static func listStart(of list: PMNode) -> Int {
        guard let start = list.int("start"), Int(Int32.min)...Int(Int32.max) ~= start else { return 1 }
        return start
    }

    /// The columns a table cell spans, bounded for the layout: a crafted `colspan` of 5e18 took the memory of as many grid
    /// columns.
    public static func colspan(of cell: PMNode) -> Int {
        min(max(cell.int("colspan") ?? 1, 1), 1_000)
    }

    /// The rows a table cell spans, bounded like `colspan` (the layout ends it at the table's last row).
    public static func rowspan(of cell: PMNode) -> Int {
        min(max(cell.int("rowspan") ?? 1, 1), 1_000)
    }

    private static func listItems(_ list: PMNode, path: String, start: Int?, state: inout State) -> [ListItem] {
        list.children.enumerated().map { index, item in
            let itemPath = "\(path).\(index)"
            let blocks = parseBlocks(item.children, path: itemPath, state: &state)
            return ListItem(id: item.string("id") ?? "p\(itemPath)", number: start.map { $0 + index }, blocks: blocks)
        }
    }

    private static func table(_ node: PMNode, path: String, state: inout State) -> TableBlock {
        let rows = node.children.enumerated().map { rowIndex, row -> TableBlock.Row in
            let rowPath = "\(path).\(rowIndex)"
            let cells = row.children.enumerated().map { cellIndex, cell -> TableBlock.Cell in
                let cellPath = "\(rowPath).\(cellIndex)"
                let colwidth = cell.attr("colwidth")?.arrayValue?.compactMap(\.doubleValue)
                return TableBlock.Cell(
                    id: cell.string("id") ?? "p\(cellPath)",
                    isHeader: cell.type == "tableHeader",
                    colspan: colspan(of: cell),
                    rowspan: rowspan(of: cell),
                    colwidth: colwidth?.isEmpty == false ? colwidth : nil,
                    backgroundColor: cell.string("backgroundColor"),
                    backgroundColorName: cell.string("backgroundColorName"),
                    blocks: parseBlocks(cell.children, path: cellPath, state: &state)
                )
            }
            return TableBlock.Row(id: row.string("id") ?? "p\(rowPath)", cells: cells)
        }
        return TableBlock(rows: rows)
    }

    private static func parseFootnotes(_ node: PMNode, path: String, state: inout State) -> [Footnote] {
        node.children.enumerated().map { index, footnote in
            let footnotePath = "\(path).\(index)"
            let id = footnote.string("id") ?? "p\(footnotePath)"
            if let dataId = footnote.string("data-id") {
                state.anchors[dataId] = id
            }
            state.anchors[id] = id
            return Footnote(id: id, blocks: parseBlocks(footnote.children, path: footnotePath, state: &state))
        }
    }

    // MARK: - Inline

    private static func textBlock(_ node: PMNode) -> TextBlock {
        TextBlock(
            inlines: inlines(of: node),
            align: node.string("textAlign").flatMap(TextAlign.init(rawValue:)),
            indent: min(max(node.int("indent") ?? 0, 0), 8)
        )
    }

    /// Width shares of a columns block, as on the web: the columns' `width` (CSS `flex`), else the `layout` preset
    /// (`columns.css`).
    public static func columnWeights(of node: PMNode) -> [Double] {
        let widths = node.children.map { $0.attr("width")?.doubleValue }
        if widths.allSatisfy({ $0 != nil }) { return widths.map { $0 ?? 1 } }
        switch node.string("layout") {
        case "two_left_sidebar": return [1, 2]
        case "two_right_sidebar": return [2, 1]
        case "three_left_wide": return [2, 1, 1]
        case "three_right_wide": return [1, 1, 2]
        case "three_with_sidebars": return [1, 2, 1]
        default: return Array(repeating: 1, count: node.children.count)
        }
    }

    /// Inline content of a text node (paragraph, heading, toggle summary) for display.
    public static func inlines(of node: PMNode) -> [Inline] {
        inlines(of: node, depth: 1)
    }

    private static func inlines(of node: PMNode, depth: Int) -> [Inline] {
        var result: [Inline] = []
        for child in node.children {
            switch child.type {
            case "text":
                guard let text = child.text, !text.isEmpty else { continue }
                result.append(.text(text, style(for: child.marks ?? [])))
            case "hardBreak":
                result.append(.hardBreak)
            case "mention":
                result.append(marked(.mention(Mention(
                    label: child.string("label"),
                    entityType: child.string("entityType").flatMap(Mention.EntityType.init(rawValue:)),
                    entityId: child.string("entityId"), slugId: child.string("slugId"), anchorId: child.string("anchorId")
                )), child))
            case "mathInline":
                result.append(marked(.mathInline(child.string("text") ?? child.plainText), child))
            case "status":
                result.append(marked(.status(text: child.string("text") ?? "", color: child.string("color") ?? "gray"), child))
            case "footnoteReference":
                result.append(marked(.footnoteReference(number: child.string("referenceNumber"), dataId: child.string("data-id")), child))
            case "integrationMention":
                result.append(marked(.integrationMention(integrationLink(child)), child))
            case "date":
                result.append(marked(.date(child.string("date")), child))
            case "templatePlaceholder":
                result.append(marked(.templatePlaceholder(hint: child.string("hint") ?? ""), child))
            case "templateVariable":
                result.append(marked(.templateVariable(name: child.string("name") ?? ""), child))
            // Docmost 0.98.1's inline preview of a web page: its title (or address), linked to the address.
            case "linkMention":
                let url = child.string("url") ?? ""
                let title = child.string("title").flatMap { $0.isEmpty ? nil : $0 } ?? url
                guard !title.isEmpty else { continue }
                let link = url.isEmpty ? [] : [PMMark(type: "link", attrs: ["href": .string(url)])]
                result.append(.text(title, style(for: (child.marks ?? []).filter { $0.type != "link" } + link)))
            // Docmost 0.98.1's place for a link to point to; it shows nothing.
            case "sectionAnchor":
                continue
            default:
                // An unknown node's content, as deep as blocks show.
                if !child.children.isEmpty, depth < maxDepth {
                    result.append(contentsOf: inlines(of: child, depth: depth + 1))
                } else if let text = child.text, !text.isEmpty {
                    result.append(.text(text, style(for: child.marks ?? [])))
                } else {
                    result.append(.unknown(type: child.type))
                }
            }
        }
        return result
    }

    private static func integrationLink(_ node: PMNode) -> IntegrationLink {
        IntegrationLink(url: node.string("url") ?? "", provider: node.string("provider") ?? "")
    }

    private static func marked(_ atom: Inline, _ node: PMNode) -> Inline {
        let style = style(for: node.marks ?? [])
        return style == InlineStyle() ? atom : .marked(atom, style)
    }

    private static func style(for marks: [PMMark]) -> InlineStyle {
        var style = InlineStyle()
        for mark in marks.compactMap(InlineMark.init) {
            switch mark {
            case .bold: style.bold = true
            case .italic: style.italic = true
            case .strike: style.strike = true
            case .underline: style.underline = true
            case .code: style.code = true
            case .superscript: style.superscript = true
            case .subscript: style.subscript = true
            case .link(let href, _): style.link = Link(href: href)
            case .highlight(let color, let colorName): style.highlight = Highlight(color: color, colorName: colorName)
            case .textColor(let color): style.textColor = color
            case .comment(let id, let resolved): style.comment = CommentMark(commentId: id, resolved: resolved)
            }
        }
        return style
    }

    // MARK: - Files and folders at other services (Docmost 0.98 and 0.99)

    /// The service of a Microsoft 365, Box or Dropbox block; nil for one the app doesn't know.
    public static func cloudService(_ node: PMNode) -> CloudItem.Service? {
        node.type.hasPrefix("microsoft") ? .microsoft : CloudItem.Service(rawValue: node.string("provider") ?? "box")
    }

    /// The block's folder, or its files: as on the web without those that have no address at the service.
    public static func cloudItems(_ node: PMNode) -> [CloudItem] {
        guard let service = cloudService(node) else { return [] }
        if node.type.hasSuffix("Folder") {
            return [CloudItem(service: service, name: node.string("name") ?? "", webUrl: node.string("webUrl"))]
        }
        return (node.attr("items")?.arrayValue ?? []).map {
            CloudItem(service: service, name: $0["name"]?.stringValue ?? "", webUrl: $0["webUrl"]?.stringValue)
        }.filter { $0.webURL != nil }
    }

    // MARK: - Docmost 0.98.1's link previews and page lists

    /// A link card's or mention's preview; `image` and `icon` only as web addresses, as the web shows them.
    public static func linkPreview(_ node: PMNode) -> WebPagePreview {
        func text(_ key: String) -> String? {
            node.string(key).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func webURL(_ key: String) -> URL? {
            guard let string = text(key), let url = URL(string: string), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host() != nil else { return nil }
            return url
        }
        return WebPagePreview(url: node.string("url") ?? "", title: text("title"), description: text("description"),
                           image: webURL("image"), icon: webURL("icon"))
    }

    /// A page list's strings (labels, space ids): the web writes strings; anything else is left out.
    private static func strings(_ node: PMNode, _ key: String) -> [String] {
        (node.attr(key)?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
    }

    private static func scope(_ node: PMNode) -> PageListScope {
        node.string("scope").flatMap(PageListScope.init(rawValue:)) ?? .current
    }

    /// Between 1 and what the server takes (`max`), as its check refuses others.
    private static func limit(_ node: PMNode, default value: Int, max: Int) -> Int {
        min(Swift.max(node.int("limit") ?? value, 1), max)
    }
}
