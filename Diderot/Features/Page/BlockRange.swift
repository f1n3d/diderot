import SwiftUI
import UniformTypeIdentifiers
import DocmostKit

/// Several blocks selected at once, from the one the selection began in to the one it reaches. Whole blocks, a list by
/// its items: iOS selects text in one text view only, and each block is its own.
struct BlockRange: Equatable {
    /// Where the selection began.
    let anchor: NodeRef
    /// Where the finger or the last tap was.
    let head: NodeRef
    /// The blocks that show selected: a list's lines one by one, any other block as a whole.
    let paths: Set<[Int]>
    /// The same blocks as they are copied: a list with only its selected items.
    let nodes: [PMNode]

    /// Blocks that hold others side by side, where a selection can begin or end between two of them. One that leaves a
    /// table cell, a column or a toggle's title takes the whole table, columns or toggle.
    private static let holders: Set<String> = [
        "blockquote", "callout", "detailsContent", "column", "tabPanel", "tableCell", "tableHeader", "transclusionSource", "footnote",
    ]

    /// Nil where one of the two is gone, or where nothing between them can be copied (two footnotes).
    init?(in document: PMNode, from anchor: NodeRef, to head: NodeRef) {
        guard let first = document.locate(anchor), let second = document.locate(head),
              anchor.type == nil || anchor.type == first.node.type, head.type == nil || head.type == second.node.type
        else { return nil }
        self.anchor = NodeRef(path: first.path, node: first.node)
        self.head = NodeRef(path: second.path, node: second.node)
        var (start, end) = second.path.precedes(first.path) ? (second.path, first.path) : (first.path, second.path)
        // One around the other: the outer.
        if end.starts(with: start) { end = start } else if start.starts(with: end) { start = end }
        var depth = min(zip(start, end).prefix { $0 == $1 }.count, start.count - 1)
        while depth > 0, !Self.holders.contains(document.node(at: Array(start.prefix(depth)))?.type ?? "") { depth -= 1 }
        let path = Array(start.prefix(depth))
        guard let holder = document.node(at: path) else { return nil }
        var paths: Set<[Int]> = []
        nodes = Self.blocks(in: holder, at: path, from: Array(start.dropFirst(depth)), to: Array(end.dropFirst(depth)), selected: &paths)
        self.paths = paths
        if nodes.isEmpty { return nil }
    }

    /// The blocks in `parent` from the one at or around `start` to the one at or around `end`: paths below `parent`, empty
    /// for its first and its last.
    private static func blocks(in parent: PMNode, at path: [Int], from start: [Int], to end: [Int], selected: inout Set<[Int]>) -> [PMNode] {
        var blocks: [PMNode] = []
        let first = start.first ?? 0, last = end.first ?? parent.children.count - 1
        for (index, child) in parent.children.enumerated() where first <= index && index <= last && child.type != "footnotes" {
            let below = path + [index]
            guard PMNode.listTypes.contains(child.type) else {
                selected.insert(below)
                blocks.append(child)
                continue
            }
            blocks += items(of: child, at: below, from: index == first ? Array(start.dropFirst()) : [],
                            to: index == last ? Array(end.dropFirst()) : [], selected: &selected)
        }
        return blocks
    }

    /// `list` with its items from `start` to `end`. Begins the selection below an item's first line, in a list nested in
    /// it, that list goes ahead of the rest, as items of `list` if it is of its kind: the item itself isn't selected.
    private static func items(of list: PMNode, at path: [Int], from start: [Int], to end: [Int], selected: inout Set<[Int]>) -> [PMNode] {
        var nested: [PMNode] = [], items: [PMNode] = []
        let first = start.first ?? 0, last = end.first ?? list.children.count - 1
        for (index, item) in list.children.enumerated() where first <= index && index <= last {
            let from = index == first ? Array(start.dropFirst()) : []
            let blocks = blocks(in: item, at: path + [index], from: from, to: index == last ? Array(end.dropFirst()) : [], selected: &selected)
            if from.first ?? 0 > 0 { nested = blocks } else { items.append(PMNode(type: item.type, attrs: item.attrs, content: blocks)) }
        }
        if !items.isEmpty, let last = nested.last, last.type == list.type { items = nested.removeLast().children + items }
        return nested + (items.isEmpty ? [] : [PMNode(type: list.type, attrs: list.attrs, content: items)])
    }
}

/// Blocks on the clipboard: as they are for the app's own paste (`DocumentModel.pasteBlocks`), as HTML for the web editor
/// and other apps, and as text with a list's marks. What only Docmost has (images, files, embeds) is in the first alone.
enum BlockClipboard {
    static let appType = "io.github.f1n3d.diderot.blocks"

    static func copy(_ nodes: [PMNode]) {
        let nodes = nodes.compactMap(forCopy)
        var item: [String: Any] = [
            UTType.html.identifier: nodes.map(html).joined(), UTType.utf8PlainText.identifier: nodes.flatMap(lines).joined(separator: "\n"),
        ]
        if let data = try? JSONEncoder().encode(nodes) { item[appType] = data }
        UIPasteboard.general.setItems([item])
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
