import CoreGraphics
import Foundation
import Testing
import UIKit
import DocmostKit
@testable import Diderot

/// Several blocks selected at once (`BlockRange`), copied (`BlockClipboard`) and pasted.
@MainActor struct BlockRangeTests {
    private static func line(_ text: String) -> PMNode {
        PMNode(type: "paragraph", attrs: ["id": .string(text)], content: text.isEmpty ? nil : [PMNode(type: "text", text: text)])
    }
    private static func item(_ content: PMNode...) -> PMNode { PMNode(type: "listItem", content: content) }
    private static func list(_ items: PMNode..., type: String = "bulletList") -> PMNode { PMNode(type: type, content: items) }

    /// A, with a1 and a2 nested in it, B and C.
    private static let page = PMNode(type: "doc", content: [
        line("Davor"),
        list(item(line("A"), list(item(line("a1")), item(line("a2")))), item(line("B")), item(line("C"))),
        PMNode(type: "callout", content: [line("x"), line("y")]),
        PMNode(type: "table", content: [PMNode(type: "tableRow", content: [
            PMNode(type: "tableCell", content: [line("Zelle 1")]), PMNode(type: "tableCell", content: [line("Zelle 2")]),
        ])]),
        PMNode(type: "footnotes", content: [
            PMNode(type: "footnote", content: [line("Note 1")]), PMNode(type: "footnote", content: [line("Note 2")]),
        ]),
    ])

    private static func range(_ start: String, _ end: String) throws -> BlockRange? {
        func ref(_ id: String) throws -> NodeRef {
            let path = try #require(page.path { $0.string("id") == id })
            return NodeRef(path: path, node: try #require(page.node(at: path)))
        }
        return BlockRange(in: page, from: try ref(start), to: try ref(end))
    }

    /// The items between two of a list, from either end, and nothing of the list besides.
    @Test func aListGoesByItsItems() throws {
        for range in [try Self.range("B", "C"), try Self.range("C", "B")] {
            #expect(range?.paths == [[1, 1, 0], [1, 2, 0]])
            #expect(range?.nodes == [Self.list(Self.item(Self.line("B")), Self.item(Self.line("C")))])
        }
        #expect(try Self.range("B", "B")?.nodes == [Self.list(Self.item(Self.line("B")))])
        // What shows selected is what is copied: an item reached by its line comes without the list nested in it.
        #expect(try Self.range("Davor", "A")?.nodes == [Self.line("Davor"), Self.list(Self.item(Self.line("A")))])
    }

    /// Begun in a nested list, the selection leaves the item around it out: the nested items go ahead of the others, in
    /// one list with them.
    @Test func aNestedListGoesWithoutTheItemAroundIt() throws {
        let range = try #require(try Self.range("a2", "B"))
        #expect(range.paths == [[1, 0, 1, 1, 0], [1, 1, 0]])
        #expect(range.nodes == [Self.list(Self.item(Self.line("a2")), Self.item(Self.line("B")))])
        #expect(try Self.range("a1", "a2")?.nodes == [Self.list(Self.item(Self.line("a1")), Self.item(Self.line("a2")))])
    }

    /// Between two blocks of a callout those; a selection that leaves it, or a table's cell, takes it whole. The page's
    /// footnotes never go with it, and two of them hold nothing in common that could.
    @Test func otherBlocksGoWholeOnceTheSelectionLeavesThem() throws {
        #expect(try Self.range("x", "y")?.paths == [[2, 0], [2, 1]])
        #expect(try Self.range("C", "x")?.paths == [[1, 2, 0], [2]])
        #expect(try Self.range("Zelle 1", "Zelle 1")?.paths == [[3, 0, 0, 0]])
        #expect(try Self.range("Zelle 1", "Zelle 2")?.paths == [[3]])
        #expect(try Self.range("Zelle 1", "Note 1")?.paths == [[3]])
        #expect(try Self.range("Note 1", "Note 2") == nil)
    }

    /// As text a list keeps its marks and levels, as HTML it is one; code and signs of HTML stay what they are.
    @Test func otherAppsGetTextAndHTML() {
        let bold = PMNode(type: "text", marks: [PMMark(type: "bold"), PMMark(type: "link", attrs: ["href": "https://a.b/?c&\"d"])], text: "fett <&>")
        let tasks = PMNode(type: "taskList", content: [
            PMNode(type: "taskItem", attrs: ["checked": true], content: [Self.line("erledigt")]),
            PMNode(type: "taskItem", attrs: ["checked": false], content: [Self.line("offen")]),
        ])
        let numbers = PMNode(type: "orderedList", attrs: ["start": 3], content: [Self.item(Self.line("drei"), Self.list(Self.item(Self.line("darin"))))])
        let nodes = [PMNode(type: "paragraph", content: [bold]), numbers, tasks, PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "a\nb")])]
        #expect(nodes.flatMap(BlockClipboard.lines) == ["fett <&>", "3. drei", "   - darin", "- [x] erledigt", "- [ ] offen", "a", "b"])
        #expect(nodes.map(BlockClipboard.html).joined() == """
            <p><strong><a href="https://a.b/?c&amp;&quot;d">fett &lt;&amp;&gt;</a></strong></p>\
            <ol start="3"><li><p>drei</p><ul><li><p>darin</p></li></ul></li></ol>\
            <ul data-type="taskList"><li data-type="taskItem" data-checked="true"><p>erledigt</p></li>\
            <li data-type="taskItem" data-checked="false"><p>offen</p></li></ul><pre><code>a\nb</code></pre>
            """)
    }

    /// A copy has no ids, and no comment or footnote of the page it is from.
    @Test func aCopyLeavesThePagesOwnBehind() {
        let text = PMNode(type: "text", marks: [PMMark(type: "comment", attrs: ["commentId": "c"]), PMMark(type: "bold")], text: "x")
        let line = PMNode(type: "paragraph", attrs: ["id": "p"], content: [text, PMNode(type: "footnoteReference", attrs: ["id": "f"])])
        #expect(BlockClipboard.forCopy(line) == PMNode(type: "paragraph", content: [PMNode(type: "text", marks: [PMMark(type: "bold")], text: "x")]))
    }

    private static func model(_ engine: FakeDocumentEngine) throws -> DocumentModel {
        let model = DocumentModel(page: try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8)), initialDocument: nil, engine: engine,
                                  readOnlyReason: nil)
        engine.sendDocument()
        return model
    }

    private static func edit(_ path: [Int], in model: DocumentModel) throws {
        let node = try #require(model.node(at: path))
        model.activate(NodeRef(path: path, node: node), node: node)
    }

    /// The selection reaches the block at the point, the innermost of several around it, or else the nearest; it follows
    /// a collaborator's change and ends with its blocks, or as another block is edited.
    @Test func theSelectionReachesTheBlockAtThePoint() throws {
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        try Self.edit([1, 1, 0], in: model)
        model.startBlockRange()
        #expect(model.blockRange?.paths == [[1, 1, 0]])
        model.blockFrames = [
            [1, 1, 0]: CGRect(x: 20, y: 100, width: 300, height: 20), [1, 2, 0]: CGRect(x: 20, y: 130, width: 300, height: 20),
            [2]: CGRect(x: 0, y: 160, width: 320, height: 80), [2, 1]: CGRect(x: 40, y: 200, width: 260, height: 20),
            [9]: CGRect(x: 0, y: 240, width: 320, height: 20),
        ]
        // On the item's bullet, left of its text.
        model.extendBlockRange(to: CGPoint(x: 5, y: 140))
        #expect(model.blockRange?.paths == [[1, 1, 0], [1, 2, 0]])
        model.extendBlockRange(to: CGPoint(x: 100, y: 210))
        #expect(model.blockRange?.head.path == [2, 1])
        // Below the last block; the frame there is a block's that is gone.
        model.extendBlockRange(to: CGPoint(x: 100, y: 500))
        #expect(model.blockRange?.paths == [[1, 1, 0], [1, 2, 0], [2]])

        model.extendBlockRange(to: CGPoint(x: 100, y: 140))
        engine.sendDocument(PMNode(type: "doc", content: [Self.line("Neu")] + Self.page.children))
        #expect(model.blockRange?.paths == [[2, 1, 0], [2, 2, 0]])
        engine.sendDocument(PMNode(type: "doc", content: [Self.line("Neu")]))
        #expect(model.blockRange == nil && !model.selectsBlocks)

        try Self.edit([0], in: model)
        model.startBlockRange()
        model.deactivate()
        #expect(model.selectsBlocks)
        try Self.edit([0], in: model)
        #expect(!model.selectsBlocks)
    }

    /// Items pasted into a list of their kind become items of it: after the line's, or in place of an empty one. Into
    /// another line they go as a list, and code takes their text.
    @Test(.timeLimit(.minutes(1))) func pastedItemsJoinTheList() async throws {
        let items = [Self.item(Self.line("1")), Self.item(Self.line("2"))]
        let copied = [PMNode(type: "bulletList", content: items)]
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            Self.list(Self.item(Self.line("A")), Self.item(Self.line(""))), Self.line("Danach"), PMNode(type: "codeBlock"),
        ]))
        let model = try Self.model(engine)

        try Self.edit([0, 0, 0], in: model)
        #expect(model.pasteBlocks(copied))
        #expect(await until { engine.inserted.count == 2 })
        #expect(engine.inserted.map(\.node) == items)
        #expect(engine.inserted.allSatisfy { $0.target == .path([0, 0], type: "listItem") && $0.position == .after })

        try Self.edit([0, 1, 0], in: model)
        #expect(model.pasteBlocks(copied))
        #expect(await until { engine.replacedWith.count == 1 })
        #expect(engine.replaced == [.path([0, 1], type: "listItem")] && engine.replacedWith == [items])

        try Self.edit([1], in: model)
        #expect(model.pasteBlocks(copied))
        #expect(await until { engine.inserted.count > 2 })
        #expect(engine.inserted[2].node == copied[0] && engine.inserted[2].target == .id("Danach", path: [1]))

        try Self.edit([2], in: model)
        #expect(!model.pasteBlocks(copied))
    }
}
