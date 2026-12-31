import SwiftUI
import UniformTypeIdentifiers
import DocmostKit

/// A selection over the page's blocks, from where it began to where it reaches: any place in their text, as in the web
/// editor. iOS selects text in one text view only, and each block is its own.
struct BlockRange: Equatable {
    struct End: Equatable {
        var ref: NodeRef
        /// Into the block's text as the engine counts (`EngineCursor`); nil for the block as a whole.
        var offset: Int?
    }

    /// Where the selection began.
    let anchor: End
    /// Where the finger or the last tap was.
    let head: End
    /// `head` comes before `anchor` on the page.
    let goesBack: Bool
    /// What is selected, in the page's order: `anchor` and `head`, or the table, columns, tabs or toggle around one of
    /// them where the other is outside its cell, column, tab or part: only whole does it go with other blocks.
    let start: End, end: End
    /// The blocks that show selected: text line by line, any other block as a whole.
    let paths: Set<[Int]>
    /// The same blocks as they are copied: a list with only its selected items, a line with only its selected text.
    let nodes: [PMNode]

    /// Blocks that go whole once the selection leaves the part of them it began in, and how far below them that part is.
    private static let closed = ["table": 2, "columns": 1, "tabs": 1, "details": 1, "footnotes": 1]
    /// Blocks that hold others below each other, which a selection can begin and end in.
    private static let open: Set<String> = ["blockquote", "callout", "transclusionSource"]
    /// The parts of closed blocks, and the open ones: a copy from within one goes without it.
    private static let holders = open.union(["detailsContent", "column", "tabPanel", "tableCell", "tableHeader", "footnote"])

    /// Nil where one of the two is gone, or where nothing between them can be copied (two footnotes).
    init?(in document: PMNode, from anchor: End, to head: End) {
        guard let first = Self.locate(anchor, in: document), let second = Self.locate(head, in: document) else { return nil }
        self.anchor = first
        self.head = second
        goesBack = second.ref.path == first.ref.path ? second.offset ?? 0 < first.offset ?? 0 : second.ref.path.precedes(first.ref.path)
        var (start, end) = goesBack ? (second, first) : (first, second)
        let paths = (start.ref.path, end.ref.path)
        start = Self.whole(start, in: document, without: paths.1)
        end = Self.whole(end, in: document, without: paths.0)
        // One around the other: the outer.
        if end.ref.path != start.ref.path {
            if end.ref.path.starts(with: start.ref.path) { end = start } else if start.ref.path.starts(with: end.ref.path) { start = end }
        }
        self.start = start
        self.end = end
        var depth = min(zip(start.ref.path, end.ref.path).prefix { $0 == $1 }.count, start.ref.path.count - 1)
        while depth > 0, !Self.holders.contains(document.node(at: Array(start.ref.path.prefix(depth)))?.type ?? "") { depth -= 1 }
        let path = Array(start.ref.path.prefix(depth))
        guard let holder = document.node(at: path) else { return nil }
        var selection = Selection(start: start, end: end)
        nodes = selection.blocks(in: holder, at: path, from: Array(start.ref.path.dropFirst(depth)), to: Array(end.ref.path.dropFirst(depth)))
        self.paths = selection.paths
        if self.paths.isEmpty { return nil }
    }

    /// The selection is within the text of one block: it goes on the clipboard as text, not as a block.
    var isTextOfOneBlock: Bool { start.ref == end.ref && start.offset != nil && end.offset != nil }

    /// The selection in `new`, which `old` it was made in became: on the same text, also where a collaborator typed before
    /// it in its line.
    func moved(to new: PMNode, from old: PMNode) -> BlockRange? {
        func moved(_ end: End, isStart: Bool) -> End {
            guard let offset = end.offset, let before = old.locate(end.ref)?.node.contentUnits, let after = new.locate(end.ref)?.node.contentUnits,
                  before != after else { return end }
            return End(ref: end.ref, offset: DocumentModel.offset(offset, movedFrom: before, to: after, after: isStart))
        }
        return BlockRange(in: new, from: moved(anchor, isStart: !goesBack), to: moved(head, isStart: goesBack))
    }

    /// The end where its block is now, at most at the end of its text.
    private static func locate(_ end: End, in document: PMNode) -> End? {
        guard let (path, node) = document.locate(end.ref), end.ref.id != nil || end.ref.type == nil || end.ref.type == node.type else { return nil }
        let isText = PMNode.editableTextTypes.contains(node.type) || node.type == "codeBlock"
        return End(ref: NodeRef(path: path, node: node), offset: isText ? end.offset.map { min($0, node.contentUnits.count) } : nil)
    }

    /// The outermost closed block around `end` with `other` outside its part, or `end`.
    private static func whole(_ end: End, in document: PMNode, without other: [Int]) -> End {
        let path = end.ref.path
        for length in 1..<max(path.count, 1) {
            let around = Array(path.prefix(length))
            guard let node = document.node(at: around), let part = closed[node.type], !other.starts(with: path.prefix(length + part)) else { continue }
            return End(ref: NodeRef(path: around, node: node), offset: nil)
        }
        return end
    }

    /// Collects what lies between the two ends.
    private struct Selection {
        let start: End, end: End
        var paths: Set<[Int]> = []

        /// The blocks in `parent` from the one at or around `from` to the one at or around `to`: paths below `parent`,
        /// empty for its first and its last. A line at an end of the selection without selected text isn't among them.
        mutating func blocks(in parent: PMNode, at path: [Int], from: [Int], to: [Int]) -> [PMNode] {
            var blocks: [PMNode] = []
            let first = from.first ?? 0, last = to.first ?? parent.children.count - 1
            for (index, child) in parent.children.enumerated() where first <= index && index <= last && child.type != "footnotes" {
                let below = path + [index]
                let inner = (from: index == first ? Array(from.dropFirst()) : [], to: index == last ? Array(to.dropFirst()) : [])
                if PMNode.listTypes.contains(child.type), start.ref.path != below {
                    blocks += items(of: child, at: below, from: inner.from, to: inner.to)
                } else if BlockRange.open.contains(child.type), start.ref.path != below {
                    let content = self.blocks(in: child, at: below, from: inner.from, to: inner.to)
                    if !content.isEmpty { blocks.append(PMNode(type: child.type, attrs: child.attrs, content: content)) }
                } else {
                    paths.insert(below)
                    if let cut = cut(child, at: below) { blocks.append(cut) }
                }
            }
            return blocks
        }

        /// `list` with its items from `from` to `to`. Begins the selection below an item's first line, in a list nested in
        /// it, that list goes ahead of the rest, as items of `list` if it is of its kind: the item itself isn't selected.
        private mutating func items(of list: PMNode, at path: [Int], from: [Int], to: [Int]) -> [PMNode] {
            var nested: [PMNode] = [], items: [PMNode] = []
            let first = from.first ?? 0, last = to.first ?? list.children.count - 1
            for (index, item) in list.children.enumerated() where first <= index && index <= last {
                let from = index == first ? Array(from.dropFirst()) : []
                let blocks = blocks(in: item, at: path + [index], from: from, to: index == last ? Array(to.dropFirst()) : [])
                // Also where the selection begins at the end of the item's line, which leaves the line out.
                let withoutLine = from.first ?? 0 > 0 || blocks.first.map { PMNode.listTypes.contains($0.type) } == true
                if withoutLine {
                    nested += blocks
                } else if !blocks.isEmpty {
                    items.append(PMNode(type: item.type, attrs: item.attrs, content: blocks))
                }
            }
            if !items.isEmpty, let last = nested.last, last.type == list.type { items = nested.removeLast().children + items }
            return nested + (items.isEmpty ? [] : [PMNode(type: list.type, attrs: list.attrs, content: items)])
        }

        /// The block with its selected text alone; nil at an end of the selection with none.
        private func cut(_ node: PMNode, at path: [Int]) -> PMNode? {
            let from = path == start.ref.path ? start.offset : nil, to = path == end.ref.path ? end.offset : nil
            guard from != nil || to != nil else { return node }
            let cut = node.cut(from: from ?? 0, to: to ?? .max)
            return cut.children.isEmpty ? nil : cut
        }
    }
}

extension PMNode {
    /// The block's content as the engine counts it: a UTF-16 unit of text each, any other inline node one.
    var contentUnits: [UInt16] { children.flatMap { child in child.text.map { Array($0.utf16) } ?? [0xFFFC] } }

    /// The block with its content from one offset to another (`contentUnits`).
    func cut(from: Int, to: Int) -> PMNode {
        var offset = 0
        let content = children.compactMap { child -> PMNode? in
            let length = child.text?.utf16.count ?? 1
            defer { offset += length }
            let part = max(from - offset, 0)..<max(min(to - offset, length), max(from - offset, 0))
            guard !part.isEmpty, part.lowerBound < length else { return nil }
            guard let text = child.text, part.count < length else { return child }
            return PMNode(type: child.type, attrs: child.attrs, marks: child.marks, text: String(decoding: Array(text.utf16)[part], as: UTF16.self))
        }
        return PMNode(type: type, attrs: attrs, content: content, marks: marks)
    }
}

/// The page's text in one piece, in which iOS counts the places of a selection (`PageSelectionView`): a line for each
/// block of text or code as the page shows it, with a line break between, and one character for any other block.
struct SelectionText {
    struct Line {
        let ref: NodeRef
        let start: Int
        let text: String
        let length: Int
        /// How many of the line's characters each child of the block shows and how many the engine counts for it; nil for
        /// a block that isn't text.
        let children: [(shown: Int, units: Int)]?

        /// The engine's offset for a place in the shown text. Inside an inline node (a mention) it is the node's near end:
        /// its start, or its end `after`.
        func units(at shown: Int, after: Bool) -> Int {
            var left = shown, units = 0
            for child in children ?? [] {
                if left >= child.shown {
                    left -= child.shown
                    units += child.units
                } else {
                    return units + (child.units > 1 ? left : left > 0 && after ? 1 : 0)
                }
            }
            return units
        }

        func shown(at units: Int) -> Int {
            var left = units, shown = 0
            for child in children ?? [] {
                if left >= child.units {
                    left -= child.units
                    shown += child.shown
                } else {
                    return shown + left
                }
            }
            return shown
        }
    }

    let lines: [Line]
    let string: NSString
    private let indices: [[Int]: Int]

    /// `previewTitle`: as the page's text blocks show an integration's mention (`InlineTextBuilder`). In a footnote (at
    /// `scope`) its lines alone, elsewhere all but the footnotes, which lie at the page's end and never go with its text.
    init(_ document: PMNode, scope: [Int]? = nil, previewTitle: @escaping (String) -> String?) {
        let builder = InlineTextBuilder(baseURL: nil, font: .body, previewTitle: previewTitle)
        var lines: [Line] = [], text = ""
        func add(_ node: PMNode, at path: [Int]) {
            for (index, child) in node.children.enumerated() {
                let below = path + [index]
                let isCode = child.type == "codeBlock" && child.string("language") != "mermaid"
                if !isCode, !PMNode.editableTextTypes.contains(child.type) {
                    if child.type == "footnotes" || child.type == "tabLabel" { continue }
                    if Self.containers.contains(child.type) { add(child, at: below) } else { append(child, at: below, text: "\u{FFFC}", children: nil) }
                    continue
                }
                var shown = "", children: [(shown: Int, units: Int)] = []
                for inline in child.children {
                    let part = isCode ? inline.text ?? "" : builder.plainText(for: ContentParser.inlines(of: PMNode(type: "paragraph", content: [inline])))
                    shown += part
                    children.append((part.utf16.count, inline.text?.utf16.count ?? 1))
                }
                append(child, at: below, text: shown, children: children)
            }
        }
        func append(_ node: PMNode, at path: [Int], text line: String, children: [(shown: Int, units: Int)]?) {
            if !lines.isEmpty { text += "\n" }
            let start = lines.last.map { $0.start + $0.length + 1 } ?? 0
            text += line
            lines.append(Line(ref: NodeRef(path: path, node: node), start: start, text: line, length: line.utf16.count, children: children))
        }
        if let scope, let node = document.node(at: scope) { add(node, at: scope) } else { add(document, at: []) }
        self.lines = lines
        indices = Dictionary(uniqueKeysWithValues: lines.indices.map { (lines[$0].ref.path, $0) })
        string = text as NSString
    }

    private static let containers = PMNode.inPlaceContainers.union(["transclusionSource", "columns", "column", "tabs", "tab", "tabPanel", "footnote"])

    /// The line of the block at `path`.
    func line(of path: [Int]) -> Line? { indices[path].map { lines[$0] } }

    /// The line a place is in: at a line break the one before it.
    func line(at position: Int) -> Line? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if lines[middle].start <= position { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? lines[low - 1] : nil
    }

    /// The place of an end of the selection: of a block as a whole, its first or its last (`after`).
    func position(of end: BlockRange.End, after: Bool) -> Int? {
        if let line = line(of: end.ref.path) {
            return line.start + (end.offset.map(line.shown) ?? (after ? line.length : 0))
        }
        let inside = lines.filter { $0.ref.path.starts(with: end.ref.path) }
        return after ? inside.last.map { $0.start + $0.length } : inside.first?.start
    }

    /// The end of a selection at a place, its later one with `after`.
    func end(at position: Int, after: Bool) -> BlockRange.End? {
        guard var line = line(at: position) else { return nil }
        if line.children == nil {
            // Behind a block without text the selection begins with the line after it, and before one it ends with the
            // line before it.
            let index = lines.firstIndex { $0.start == line.start } ?? 0, isBehind = position > line.start
            guard isBehind != after, lines.indices.contains(index + (after ? -1 : 1)) else { return .init(ref: line.ref, offset: nil) }
            line = lines[index + (after ? -1 : 1)]
            return .init(ref: line.ref, offset: line.children == nil ? nil : after ? line.units(at: line.length, after: true) : 0)
        }
        return .init(ref: line.ref, offset: line.units(at: position - line.start, after: after))
    }
}

/// Blocks on the clipboard: as they are for the app's own paste (`DocumentModel.pasteBlocks`), as HTML for the web editor
/// and other apps, and as text with a list's marks. What only Docmost has (images, files, embeds) is in the first alone.
enum BlockClipboard {
    static let appType = "io.github.f1n3d.diderot.blocks"
    private static let serverType = "io.github.f1n3d.diderot.server"

    /// `asText`: a part of one line, which another line takes in its text, not as a block after it.
    static func copy(_ nodes: [PMNode], asText: Bool = false, from server: URL?) {
        let nodes = nodes.compactMap(forCopy)
        var item: [String: Any] = [
            UTType.html.identifier: nodes.map(html).joined(), UTType.utf8PlainText.identifier: nodes.flatMap(lines).joined(separator: "\n"),
        ]
        if !asText, let data = try? JSONEncoder().encode(nodes) { item[appType] = data }
        if let server { item[serverType] = Data(server.absoluteString.utf8) }
        UIPasteboard.general.setItems([item])
    }

    /// The blocks copied last, if nothing else was copied since.
    static var blocks: [PMNode] {
        UIPasteboard.general.data(forPasteboardType: appType).flatMap { try? JSONDecoder().decode([PMNode].self, from: $0) } ?? []
    }

    /// They are from a page on `server`, which knows them then, whatever version the app takes it for.
    static func isFrom(_ server: URL?) -> Bool {
        guard let server else { return false }
        return UIPasteboard.general.data(forPasteboardType: serverType) == Data(server.absoluteString.utf8)
    }

    /// Without ids, and without what belongs to the page: a comment's mark and a footnote's number would point to nothing
    /// on another one.
    static func forCopy(_ node: PMNode) -> PMNode? {
        func copy(_ node: PMNode) -> PMNode? {
            guard node.type != "footnoteReference" else { return nil }
            return PMNode(type: node.type, attrs: node.attrs, content: node.content?.compactMap(copy),
                          marks: node.marks?.filter { $0.type != "comment" }, text: node.text)
        }
        return copy(node.strippingIds())
    }

    static func html(_ node: PMNode) -> String {
        let content = node.children.map(html).joined()
        switch node.type {
        case "text": return (node.marks ?? []).reversed().reduce(escaped(node.text ?? "")) { marked($0, by: $1) }
        case "hardBreak": return "<br>"
        case "paragraph", "detailsSummary": return "<p>\(content)</p>"
        case "heading":
            let level = min(max(node.int("level") ?? 1, 1), 6)
            return "<h\(level)>\(content)</h\(level)>"
        case "bulletList": return "<ul>\(content)</ul>"
        case "orderedList": return "<ol start=\"\(ContentParser.listStart(of: node))\">\(content)</ol>"
        case "listItem": return "<li>\(content)</li>"
        // As Tiptap writes them, which the web editor reads.
        case "taskList": return "<ul data-type=\"taskList\">\(content)</ul>"
        case "taskItem": return "<li data-type=\"taskItem\" data-checked=\"\(node.bool("checked") == true)\">\(content)</li>"
        case "blockquote": return "<blockquote>\(content)</blockquote>"
        case "codeBlock": return "<pre><code>\(content)</code></pre>"
        case "horizontalRule": return "<hr>"
        case "table": return "<table><tbody>\(content)</tbody></table>"
        case "tableRow": return "<tr>\(content)</tr>"
        case "tableCell", "tableHeader":
            let tag = node.type == "tableCell" ? "td" : "th"
            return "<\(tag) colspan=\"\(node.int("colspan") ?? 1)\" rowspan=\"\(node.int("rowspan") ?? 1)\">\(content)</\(tag)>"
        case "mathBlock": return "<p>\(escaped(node.string("text") ?? ""))</p>"
        default: return node.children.isEmpty ? escaped(inlineText([node])) : content
        }
    }

    private static func marked(_ html: String, by mark: PMMark) -> String {
        switch InlineMark(mark) {
        case .bold: "<strong>\(html)</strong>"
        case .italic: "<em>\(html)</em>"
        case .strike: "<s>\(html)</s>"
        case .underline: "<u>\(html)</u>"
        case .code: "<code>\(html)</code>"
        case .superscript: "<sup>\(html)</sup>"
        case .subscript: "<sub>\(html)</sub>"
        case .link(let href, _): "<a href=\"\(escaped(href))\">\(html)</a>"
        case .highlight: "<mark>\(html)</mark>"
        case .textColor(let color): "<span style=\"color: \(escaped(color))\">\(html)</span>"
        case .comment, nil: html
        }
    }

    private static func escaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    static func lines(_ node: PMNode) -> [String] {
        switch node.type {
        case "paragraph", "heading", "detailsSummary": return inlineText(node.children).components(separatedBy: "\n")
        case "codeBlock": return node.plainText.components(separatedBy: "\n")
        case "horizontalRule": return ["---"]
        case "mathBlock": return [node.string("text") ?? ""]
        case "tableRow": return [node.children.map { $0.children.flatMap(lines).joined(separator: " ") }.joined(separator: "\t")]
        case "bulletList", "orderedList", "taskList":
            return node.children.enumerated().flatMap { index, item in
                let number = node.type == "orderedList" ? "\(ContentParser.listStart(of: node) + index). " : "- "
                let box = node.type == "taskList" ? item.bool("checked") == true ? "[x] " : "[ ] " : ""
                let lines = item.children.flatMap(lines)
                return [number + box + (lines.first ?? "")] + lines.dropFirst().map { String(repeating: " ", count: number.count) + $0 }
            }
        default: return node.children.flatMap(lines)
        }
    }

    private static func inlineText(_ inlines: [PMNode]) -> String {
        InlineTextBuilder(baseURL: nil, font: .body).plainText(for: ContentParser.inlines(of: PMNode(type: "paragraph", content: inlines)))
    }
}
