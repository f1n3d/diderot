import Foundation
import DocmostKit

/// Finding blocks in a document: by path, by id, by what encloses them, and where text lies before or under a path. Pure
/// functions of a document, for the page's copy and the engine's alike.
extension PMNode {
    /// Blocks the page edits as text; a code block it edits as code.
    static let editableTextTypes: Set<String> = ["paragraph", "heading", "detailsSummary"]
    /// Lists, whose items on the page's top level are elements of their own (`DocumentModel.elements`).
    static let listTypes: Set<String> = ["bulletList", "orderedList", "taskList"]

    /// Containers whose content is edited directly (unlike columns, synced blocks, etc.).
    static let inPlaceContainers: Set<String> = [
        "bulletList", "orderedList", "listItem", "taskList", "taskItem", "blockquote", "callout",
        "details", "detailsContent", "table", "tableRow", "tableCell", "tableHeader",
    ]

    /// The node at `path` (child indices from this node); nil when there is none.
    func node(at path: [Int]) -> PMNode? {
        var current = self
        for index in path {
            guard current.children.indices.contains(index) else { return nil }
            current = current.children[index]
        }
        return current
    }

    /// Path of the first node in document order that `matches`.
    func path(where matches: (PMNode) -> Bool) -> [Int]? {
        func search(_ node: PMNode, _ path: [Int]) -> [Int]? {
            for (index, child) in node.children.enumerated() {
                if matches(child) { return path + [index] }
                if let found = search(child, path + [index]) { return found }
            }
            return nil
        }
        return search(self, [])
    }

    /// Path and node of a block: by its ID (stable when something before it changes), otherwise by path. An ID found more
    /// than once (a synced block unsynced on the web keeps its source's) counts only at `ref.path`, where the app saw the
    /// block: the first could be the source, and an edit there shows on every page that embeds it. As the engine finds
    /// blocks (`locate` in Engine/src/steps.ts).
    func locate(_ ref: NodeRef) -> (path: [Int], node: PMNode)? {
        guard let id = ref.id else { return node(at: ref.path).map { (ref.path, $0) } }
        if let seen = node(at: ref.path), seen.string("id") == id { return (ref.path, seen) }
        let found = paths(where: { $0.string("id") == id }, limit: 2)
        guard found.count == 1, let path = found.first, let node = node(at: path) else { return nil }
        return (path, node)
    }

    /// Paths of the nodes that match, in document order, at most `limit`.
    func paths(where matches: (PMNode) -> Bool, limit: Int = .max) -> [[Int]] {
        var found: [[Int]] = []
        func search(_ node: PMNode, _ path: [Int]) {
            for (index, child) in node.children.enumerated() where found.count < limit {
                if matches(child) { found.append(path + [index]) }
                search(child, path + [index])
            }
        }
        search(self, [])
        return found
    }

    /// Types of a node's ancestors, excluding the node.
    func ancestorTypes(of path: [Int]) -> Set<String> {
        var types: Set<String> = []
        var current = self
        for index in path.dropLast() {
            guard current.children.indices.contains(index) else { break }
            current = current.children[index]
            types.insert(current.type)
        }
        return types
    }

    /// Path of the nearest ancestor (not the node itself) whose type is one of `types`.
    func ancestorPath(of path: [Int], types: Set<String>) -> [Int]? {
        for length in stride(from: path.count - 1, through: 1, by: -1) {
            let prefix = Array(path.prefix(length))
            if let type = node(at: prefix)?.type, types.contains(type) { return prefix }
        }
        return nil
    }

    /// The blocks whose actions the keyboard bar offers while the cursor is in them (`EditorToolbar`).
    static let barContainerTypes = listTypes.union(["blockquote", "details", "callout", "columns", "tabs", "table"])

    /// Whether it has a line for the cursor, text or code, so that the keyboard bar can offer its actions.
    var holdsCursor: Bool {
        Self.editableTextTypes.contains(type) || type == "codeBlock" || children.contains(where: \.holdsCursor)
    }

    /// The paths of these blocks around a path, the nearest first. A list stands for the list it is nested in, as a list
    /// and its nested ones show as one block.
    func barContainers(of path: [Int]) -> [[Int]] {
        var found: [[Int]] = []
        for length in stride(from: path.count - 1, through: 1, by: -1) {
            let prefix = Array(path.prefix(length))
            guard let type = node(at: prefix)?.type, Self.barContainerTypes.contains(type) else { continue }
            // Right around the list found last (list, item, list): the same list block.
            if Self.listTypes.contains(type), let last = found.last, last.count == length + 2,
               let inner = node(at: last)?.type, Self.listTypes.contains(inner) {
                found[found.count - 1] = prefix
            } else {
                found.append(prefix)
            }
        }
        return found
    }

    /// Where the `index`-th child of type `type` is among the children: an atom in a block's text, which a link to it
    /// names by its number among those of its type.
    func childPosition(ofType type: String, index: Int) -> Int? {
        let positions = children.indices.filter { children[$0].type == type }
        return positions.indices.contains(index) ? positions[index] : nil
    }

    /// `path`, or the first text under it, down through first children (a table's first cell, a list's first item);
    /// it stops at a block without children (an image, a formula).
    func textPath(from path: [Int]) -> [Int] {
        var path = path
        while let node = node(at: path), !Self.editableTextTypes.contains(node.type), node.type != "codeBlock", !node.children.isEmpty {
            path.append(0)
        }
        return path
    }

    /// The block that the keyboard bar's trash takes with the cursor in the line at `path`, which is empty if `isEmpty`
    /// (what was typed may not be in the document yet): the line, or the block around it where the line can't go alone, as
    /// an empty one comes back in its place. So a toggle goes for its title, a callout for its only line, and columns,
    /// tabs, a table, a synced block or a toggle without a title for an empty line that is all there is in its column, tab,
    /// cell or content. Nil where nothing would go: an empty line that is all a footnote or the page holds.
    func trashPath(for path: [Int], isEmpty: Bool) -> [Int]? {
        let around = Array(path.dropLast())
        guard let line = node(at: path), line.type != "codeBlock", let parent = node(at: around) else { return path }
        if line.type == "detailsSummary" { return around }
        guard parent.children.count == 1 else { return path }
        if parent.type == "callout" { return around }
        guard isEmpty else { return path }
        switch parent.type {
        case "transclusionSource": return around
        case "column": return Array(around.dropLast())
        case "tabPanel", "tableCell", "tableHeader": return Array(around.dropLast(2))
        case "detailsContent":
            // Below a title the line goes alone: a toggle's content can be empty.
            let toggle = Array(around.dropLast())
            return node(at: toggle + [0])?.children.isEmpty == false ? path : toggle
        case "doc", "footnote": return nil
        default: return path
        }
    }

    /// Last directly editable text or non-mermaid code block before `path` in document order, where Backspace goes: in a
    /// table its last cell, in columns the last one, for a collapsed toggle its summary, and in tabs the first tab, or the
    /// one `path` is in (the others don't show).
    func lastTextBlock(before path: [Int]) -> NodeRef? {
        var result: NodeRef?
        /// Visits the children in document order; returns `false` once `path` is reached.
        func visit(_ node: PMNode, at nodePath: [Int]) -> Bool {
            for (index, child) in node.children.enumerated() {
                let childPath = nodePath + [index]
                let isAncestor = childPath.count < path.count && path.starts(with: childPath)
                guard isAncestor || childPath.precedes(path) else { return false }
                if Self.editableTextTypes.contains(child.type) || (child.type == "codeBlock" && child.string("language") != "mermaid") {
                    if !isAncestor { result = NodeRef(path: childPath, node: child) }
                } else if child.type == "details", child.bool("open") != true, !isAncestor {
                    if let summary = child.children.first, summary.type == "detailsSummary" {
                        result = NodeRef(path: childPath + [0], node: summary)
                    }
                } else if child.type == "tabs" {
                    let tab = childPath + [isAncestor ? path[childPath.count] : 0]
                    if let panel = self.node(at: tab)?.children.last, !visit(panel, at: tab + [1]) { return false }
                } else if Self.inPlaceContainers.contains(child.type) || Self.arrowContainers.contains(child.type) {
                    if !visit(child, at: childPath) { return false }
                }
            }
            return true
        }
        _ = visit(self, at: [])
        return result
    }

    /// The text blocks ↑ and ↓ go through, in reading order: directly editable text and non-mermaid code, also in lists,
    /// quotes, callouts, open toggles, tables, columns and synced blocks; a collapsed toggle by its title alone. Not
    /// into tabs, whose other panels don't show.
    func arrowTextBlocks() -> [NodeRef] {
        var refs: [NodeRef] = []
        func visit(_ node: PMNode, at nodePath: [Int]) {
            for (index, child) in node.children.enumerated() {
                let childPath = nodePath + [index]
                if Self.editableTextTypes.contains(child.type) || (child.type == "codeBlock" && child.string("language") != "mermaid") {
                    refs.append(NodeRef(path: childPath, node: child))
                } else if child.type == "details", child.bool("open") != true {
                    if let summary = child.children.first, summary.type == "detailsSummary" {
                        refs.append(NodeRef(path: childPath + [0], node: summary))
                    }
                } else if Self.inPlaceContainers.contains(child.type) || Self.arrowContainers.contains(child.type) {
                    visit(child, at: childPath)
                }
            }
        }
        visit(self, at: [])
        return refs
    }

    private static let arrowContainers: Set<String> = ["columns", "column", "transclusionSource"]

    /// The document with blocks replaced by `overrides`, by their identity (`NodeRef.identity`).
    func applyingOverrides(_ overrides: [String: PMNode]) -> PMNode {
        func apply(to node: PMNode, path: [Int]) -> PMNode {
            let ref = NodeRef(path: path, node: node)
            // Kept by path for a block without an id: it stands only for a block of its type.
            if !path.isEmpty, let override = overrides[ref.identity], override.type == node.type { return override }
            guard let content = node.content else { return node }
            let children = content.enumerated().map { apply(to: $0.element, path: path + [$0.offset]) }
            return PMNode(type: node.type, attrs: node.attrs, content: children, marks: node.marks, text: node.text)
        }
        return overrides.isEmpty ? self : apply(to: self, path: [])
    }

    /// The types of the node and of all in it.
    var types: Set<String> { children.reduce(into: [type]) { $0.formUnion($1.types) } }

    /// The node without its own and its descendants' ids, for a copy. A table column without a width gets 0 in a cell's
    /// list: Docmost 0.99's web editor deletes cells whose list has a gap (Engine/FORMAT.md).
    func strippingIds() -> PMNode {
        var attrs = self.attrs
        attrs?["id"] = nil
        if let widths = attrs?["colwidth"]?.arrayValue { attrs?["colwidth"] = .array(widths.map { .number($0.doubleValue ?? 0) }) }
        return PMNode(type: type, attrs: attrs?.isEmpty == true ? nil : attrs, content: content?.map { $0.strippingIds() }, marks: marks, text: text)
    }

    /// The node to be put on `page`, with the HTML blocks the page holds already marked as copies: an HTML block's HTML is on
    /// the server under its id, and the web lets nobody change it through the copy, but offers to give that its own ("Copy
    /// here", Docmost 0.99). One that was cut isn't there anymore, and keeps its HTML; one from another page the web tells
    /// by itself.
    func markingHTMLCopies(on page: PMNode) -> PMNode {
        var held: Set<String> = []
        func collect(_ node: PMNode) {
            if node.type == "htmlBlock", node.string("copyToken") == nil, let id = node.string("htmlBlockId") { held.insert(id) }
            node.children.forEach(collect)
        }
        func mark(_ node: PMNode) -> PMNode {
            var attrs = node.attrs
            if node.type == "htmlBlock", node.string("copyToken") != nil || node.string("htmlBlockId").map(held.contains) == true {
                attrs?["copyToken"] = .string(UUID().uuidString.lowercased())
            }
            return PMNode(type: node.type, attrs: attrs, content: node.content?.map(mark), marks: node.marks, text: node.text)
        }
        collect(page)
        return mark(self)
    }
}

extension [Int] {
    /// This path comes before `other` in document order and is neither `other` itself nor an ancestor of it.
    func precedes(_ other: [Int]) -> Bool {
        for (x, y) in zip(self, other) where x != y { return x < y }
        return false
    }
}
