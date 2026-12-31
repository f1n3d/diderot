import Foundation

/// Typed page document for rendering. Unknown nodes are kept as `.unknown`.
public struct ContentDocument: Sendable, Hashable {
    public let blocks: [Block]
    public let footnotes: [Footnote]
    /// Anchor (heading `id`, synced-block `id`, footnote `id` and `data-id`) → block or footnote ID.
    public let anchors: [String: String]

    public static let empty = ContentDocument(blocks: [], footnotes: [], anchors: [:])

    public var isEmpty: Bool { blocks.isEmpty }
}

extension ContentDocument {
    /// Parses `Page.content`; `nil` or a string (Markdown/HTML format) yields an empty document.
    /// A comment as the web's comment editor makes and shows it (text, lists, quotes, code, links, mentions). Other
    /// blocks (media, math, diagrams, embeds, synced blocks, databases), which only crafted comments carry, show as
    /// unsupported and load nothing: they told other hosts who read the comments, or loaded huge files.
    public init(commentJSON json: JSONValue?) {
        self.init(blocks: ContentDocument(json: json).blocks.map(Self.commentBlock), footnotes: [], anchors: [:])
    }

    private static func commentBlock(_ block: Block) -> Block {
        func items(_ items: [ListItem]) -> [ListItem] {
            items.map { ListItem(id: $0.id, number: $0.number, blocks: $0.blocks.map(commentBlock)) }
        }
        switch block.kind {
        case .paragraph, .heading, .horizontalRule, .tooDeep:
            return block
        // The web shows a Mermaid source in a comment as plain code.
        case .codeBlock(let language, let code):
            return language == "mermaid" ? Block(id: block.id, kind: .codeBlock(language: nil, code: code)) : block
        case .blockquote(let blocks): return Block(id: block.id, kind: .blockquote(blocks.map(commentBlock)))
        case .bulletList(let list): return Block(id: block.id, kind: .bulletList(items(list)))
        case .orderedList(let list): return Block(id: block.id, kind: .orderedList(items(list)))
        case .image: return Block(id: block.id, kind: .unknown(type: "image", []))
        case .media(let media): return Block(id: block.id, kind: .unknown(type: media.kind.rawValue, []))
        case .unknown(let type, _): return Block(id: block.id, kind: .unknown(type: type, []))
        default: return Block(id: block.id, kind: .unknown(type: "block", []))
        }
    }

    public init(json: JSONValue?) {
        guard let json, let node = PMNode(json: json) else {
            self = .empty
            return
        }
        self = ContentParser.parse(node)
    }
}

public struct Block: Sendable, Hashable, Identifiable {
    public let id: String
    public let kind: Kind

    public indirect enum Kind: Sendable, Hashable {
        case paragraph(TextBlock)
        case heading(level: Int, TextBlock)
        case blockquote([Block])
        case bulletList([ListItem])
        case orderedList([ListItem])
        case taskList([TaskItem])
        case codeBlock(language: String?, code: String)
        case horizontalRule
        case callout(kind: CalloutKind, icon: String?, [Block])
        case details(open: Bool, summary: [Inline], [Block])
        case image(ImageBlock)
        case media(MediaBlock)
        case table(TableBlock)
        /// Column contents and their width shares (see `ContentParser.columnWeights(of:)`).
        case columns([[Block]], weights: [Double])
        case mathBlock(String)
        /// `heading` as the block gives it (empty: "Subpages"), and whether it hides it (Docmost 0.98.1).
        case subpages(sortBy: SubpagesSort, heading: String = "", hidesHeading: Bool = false)
        /// Tabs: one shows at a time (Docmost 0.97).
        case tabs([TabItem])
        /// A link to another service shown as a card (Docmost 0.97).
        case integrationCard(IntegrationLink)
        /// A web page's preview as the server read it when the link was added (Docmost 0.98.1).
        case linkCard(WebPagePreview)
        /// The pages changed last, as the block's filter says (Docmost 0.98.1).
        case recentlyUpdated(RecentlyUpdatedQuery, hidesHeading: Bool)
        /// Pages with the block's labels (Docmost 0.98.1).
        case pagesByLabel(PagesByLabelQuery)
        /// Files in SharePoint or OneDrive (Docmost 0.98), Box or Dropbox (0.99): the ones with an address the web keeps.
        case cloudFiles([CloudItem], CloudItem.Service)
        /// A folder in one of them.
        case cloudFolder(CloudItem)
        /// HTML the server keeps apart from the page and the web shows in a frame (Docmost 0.99).
        case htmlBlock
        case transclusionSource([Block])
        case transclusionReference(sourcePageId: String?, transclusionId: String?)
        case base(pageId: String?)
        case pageBreak
        case unknown(type: String, [Block])
        /// Content deeper than `ContentParser.maxDepth`, not shown.
        case tooDeep
    }
}

public enum TextAlign: String, Sendable, Hashable {
    case left, center, right, justify
}

public struct TextBlock: Sendable, Hashable {
    public let inlines: [Inline]
    public let align: TextAlign?
    public let indent: Int

    public init(inlines: [Inline], align: TextAlign? = nil, indent: Int = 0) {
        self.inlines = inlines
        self.align = align
        self.indent = indent
    }
}

public struct ListItem: Sendable, Hashable, Identifiable {
    public let id: String
    /// Running number in ordered lists (`start` + index).
    public let number: Int?
    public let blocks: [Block]
}

public struct TaskItem: Sendable, Hashable, Identifiable {
    public let id: String
    public let checked: Bool
    public let blocks: [Block]
}

public enum CalloutKind: String, Sendable, Hashable, CaseIterable {
    case `default`, info, note, success, warning, danger
}

/// One tab of a tabs block.
public struct TabItem: Sendable, Hashable, Identifiable {
    /// The tab's `id`, or one from its position while the id is missing or an earlier tab has it (Docmost gives the
    /// tab a new id with the next edit).
    public let id: String
    /// The label as plain text; empty if the tab has none.
    public let label: String
    public let blocks: [Block]
}

/// A link to an issue, pull request, design, message … in another service, which the server can describe
/// (`Endpoints.Integrations.unfurl`).
public struct IntegrationLink: Sendable, Hashable {
    public let url: String
    /// The service, e.g. `github`, `linear`, `figma`.
    public let provider: String

    public init(url: String, provider: String) {
        self.url = url
        self.provider = provider
    }
}

/// A file or folder in SharePoint or OneDrive (Docmost 0.98's Microsoft 365 blocks), Box or Dropbox (0.99's).
public struct CloudItem: Sendable, Hashable {
    /// The raw values are the `provider` of 0.99's blocks; the Microsoft 365 blocks have types of their own.
    public enum Service: String, Sendable, Hashable {
        case microsoft, box, dropbox

        func owns(_ host: String) -> Bool {
            switch self {
            case .microsoft: host == "sharepoint.com" || host.hasSuffix(".sharepoint.com")
            case .box: host == "box.com" || host.hasSuffix(".box.com")
            case .dropbox: host == "dropbox.com" || host == "www.dropbox.com"
            }
        }
    }

    public let service: Service
    public let name: String
    /// Only an `https` address at the service, without credentials, as the web keeps them: anything else is no address.
    public let webURL: URL?

    public init(service: Service, name: String, webUrl: String?) {
        self.service = service
        self.name = name
        webURL = Self.url(webUrl, at: service)
    }

    private static func url(_ value: String?, at service: Service) -> URL? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), value.hasPrefix("https://"),
              let components = URLComponents(string: value), components.scheme == "https",
              let host = components.host?.lowercased(), service.owns(host),
              components.user == nil, components.password == nil, components.port == nil || components.port == 443
        else { return nil }
        return components.url
    }

    /// What the block shows: the name, else the address.
    public var title: String { name.isEmpty ? (webURL?.absoluteString ?? "") : name }
}

/// The order of a sub-pages block's pages, as the web offers it.
public enum SubpagesSort: String, Sendable, Hashable, CaseIterable {
    /// As in the page tree.
    case manual = "default"
    case titleAscending = "title-asc"
    case recent
}

/// Width/height of a media node: pixels/points or percent of the container.
public enum Length: Sendable, Hashable {
    case points(Double)
    case percent(Double)

    public init?(json: JSONValue?) {
        guard let json else { return nil }
        // Finite only: "nan%" or "inf" from crafted content can't size anything.
        if let number = json.doubleValue {
            guard number.isFinite else { return nil }
            self = .points(number)
        } else if let text = json.stringValue?.trimmingCharacters(in: .whitespaces), !text.isEmpty {
            if text.hasSuffix("%"), let value = Double(text.dropLast()), value.isFinite {
                self = .percent(value)
            } else if let value = Double(text.replacingOccurrences(of: "px", with: "")), value.isFinite {
                self = .points(value)
            } else {
                return nil
            }
        } else {
            return nil
        }
    }
}

public enum MediaAlign: String, Sendable, Hashable {
    case left, center, right
}

public struct ImageBlock: Sendable, Hashable {
    public let src: String?
    public let alt: String?
    public let width: Length?
    public let aspectRatio: Double?
    public let align: MediaAlign
    /// Where a tap on the image goes instead of showing it full screen (Docmost 0.98.1), as the document gives it.
    public let href: String?

    public init(src: String?, alt: String?, width: Length?, aspectRatio: Double?, align: MediaAlign, href: String? = nil) {
        self.src = src
        self.alt = alt
        self.width = width
        self.aspectRatio = aspectRatio
        self.align = align
        self.href = href
    }
}

/// A web page's preview in a link card or mention (Docmost 0.98.1): what the server read from the page when the link was
/// added. `image` and `icon` only as `http` or `https` addresses, as the web shows them.
public struct WebPagePreview: Sendable, Hashable {
    public let url: String
    public let title: String?
    public let description: String?
    public let image: URL?
    public let icon: URL?

    public init(url: String, title: String? = nil, description: String? = nil, image: URL? = nil, icon: URL? = nil) {
        self.url = url
        self.title = title
        self.description = description
        self.image = image
        self.icon = icon
    }

    /// The address as the web's card shows it below the title: host and path, without the scheme and trailing slashes.
    public var location: String {
        guard let components = URLComponents(string: url), let host = components.host else { return url }
        var path = components.percentEncodedPath.removingPercentEncoding ?? components.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + path
    }
}

/// Which spaces a page list draws from (Docmost 0.98.1): the page's own, the whole workspace or the block's `spaceIds`.
public enum PageListScope: String, Sendable, Hashable {
    case current, workspace, spaces
}

/// Whether a page needs one of the labels or all of them.
public enum LabelMatch: String, Sendable, Hashable {
    case any, all
}

/// A "Recently updated" block's filter (Docmost 0.98.1), sent as it is to `pages/recently-updated`.
public struct RecentlyUpdatedQuery: Sendable, Hashable {
    public var limit: Int
    public var scope: PageListScope
    public var spaceIds: [String]
    public var excludeSpaceIds: [String]
    public var labels: [String]
    public var excludeLabels: [String]
    public var match: LabelMatch

    public init(limit: Int = 15, scope: PageListScope = .current, spaceIds: [String] = [], excludeSpaceIds: [String] = [],
                labels: [String] = [], excludeLabels: [String] = [], match: LabelMatch = .any) {
        self.limit = limit
        self.scope = scope
        self.spaceIds = spaceIds
        self.excludeSpaceIds = excludeSpaceIds
        self.labels = labels
        self.excludeLabels = excludeLabels
        self.match = match
    }
}

/// A "Pages by label" block (Docmost 0.98.1): its filter for `labels/query-pages`, its heading and what its rows show.
public struct PagesByLabelQuery: Sendable, Hashable {
    public enum Sort: String, Sendable, Hashable {
        case title, createdAt, updatedAt
    }

    public var labels: [String]
    public var match: LabelMatch
    public var excludeLabels: [String]
    public var scope: PageListScope
    public var spaceIds: [String]
    public var sortBy: Sort
    public var ascending: Bool
    public var limit: Int
    public var excludesCurrentPage: Bool
    /// Empty: "Pages by label".
    public var heading: String
    public var showsLabels: Bool
    public var showsSpace: Bool

    public init(labels: [String] = [], match: LabelMatch = .any, excludeLabels: [String] = [], scope: PageListScope = .current,
                spaceIds: [String] = [], sortBy: Sort = .title, ascending: Bool = true, limit: Int = 15,
                excludesCurrentPage: Bool = false, heading: String = "", showsLabels: Bool = false, showsSpace: Bool = false) {
        self.labels = labels
        self.match = match
        self.excludeLabels = excludeLabels
        self.scope = scope
        self.spaceIds = spaceIds
        self.sortBy = sortBy
        self.ascending = ascending
        self.limit = limit
        self.excludesCurrentPage = excludesCurrentPage
        self.heading = heading
        self.showsLabels = showsLabels
        self.showsSpace = showsSpace
    }
}

public struct MediaBlock: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        case video, audio, attachment, pdf, drawio, excalidraw, embed, youtube
    }

    public let kind: Kind
    /// The node's `src` or `url`.
    public let src: String?
    public let attachmentId: String?
    public let name: String?
    public let size: Int?
    public let provider: String?
    /// A file another client is still uploading (Docmost 0.96 and later): the web puts the node in without the file,
    /// and with a `placeholder`, until the server has it.
    public let isUploading: Bool
    /// A video's or a diagram's width, alignment and alt text, as the web's resize bars and menu set them.
    public let width: Length?
    public let align: MediaAlign
    public let alt: String?
}

public struct TableBlock: Sendable, Hashable {
    public struct Cell: Sendable, Hashable, Identifiable {
        public let id: String
        public let isHeader: Bool
        public let colspan: Int
        public let rowspan: Int
        public let colwidth: [Double]?
        public let backgroundColor: String?
        public let backgroundColorName: String?
        public let blocks: [Block]
    }

    public struct Row: Sendable, Hashable, Identifiable {
        public let id: String
        public let cells: [Cell]
    }

    public let rows: [Row]
}

public struct Footnote: Sendable, Hashable, Identifiable {
    public let id: String
    public let blocks: [Block]
}

// MARK: - Inline

public enum Inline: Sendable, Hashable {
    case text(String, InlineStyle)
    case hardBreak
    case mention(Mention)
    case mathInline(String)
    case status(text: String, color: String)
    case footnoteReference(number: String?, dataId: String?)
    /// A link to another service shown inline (Docmost 0.97).
    case integrationMention(IntegrationLink)
    /// A day (Docmost 0.98): `YYYY-MM-DD` as stored, which `CalendarDay` reads.
    case date(String?)
    /// A template's hint (Docmost 0.98), shown in its place until one types there.
    case templatePlaceholder(hint: String)
    /// A template's field (Docmost 0.98, templates only), filled in when a page is made from the template.
    case templateVariable(name: String)
    /// An atom (mention, formula, status …) with marks: the web keeps formatting, links and comments on the whole atom.
    indirect case marked(Inline, InlineStyle)
    case unknown(type: String)
}

public struct InlineStyle: Sendable, Hashable {
    public var bold = false
    public var italic = false
    public var strike = false
    public var underline = false
    public var code = false
    public var superscript = false
    public var `subscript` = false
    public var link: Link?
    public var highlight: Highlight?
    public var textColor: String?
    public var comment: CommentMark?
}

/// A link as the reader opens it, by its address. The service the web recognized it as (`integrationProvider`) matters
/// only while editing, where `InlineAttributedText` keeps it.
public struct Link: Sendable, Hashable {
    public let href: String

    public init(href: String) {
        self.href = href
    }
}

public struct Highlight: Sendable, Hashable {
    public let color: String?
    public let colorName: String?
}

public struct CommentMark: Sendable, Hashable {
    public let commentId: String?
    public let resolved: Bool
}

public struct Mention: Sendable, Hashable {
    public enum EntityType: String, Sendable, Hashable {
        case user, page
    }

    public let label: String?
    public let entityType: EntityType?
    public let entityId: String?
    public let slugId: String?
    public let anchorId: String?
}
