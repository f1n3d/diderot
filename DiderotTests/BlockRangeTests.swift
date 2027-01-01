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

    private static func end(_ id: String, _ offset: Int? = nil) throws -> BlockRange.End {
        let path = try #require(page.path { $0.string("id") == id })
        return .init(ref: NodeRef(path: path, node: try #require(page.node(at: path))), offset: offset)
    }

    private static func range(_ start: String, _ end: String) throws -> BlockRange? {
        BlockRange(in: page, from: try Self.end(start), to: try Self.end(end))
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

    /// The first and the last line go with their selected text alone, from either end; without any they aren't in it.
    @Test func linesAtTheEndsGoWithTheirSelectedText() throws {
        for range in [BlockRange(in: Self.page, from: try Self.end("Davor", 2), to: try Self.end("A", 1)),
                      BlockRange(in: Self.page, from: try Self.end("A", 1), to: try Self.end("Davor", 2))] {
            #expect(range?.nodes == [Self.cut("Davor", "vor"), Self.list(Self.item(Self.line("A")))])
            #expect(range?.isTextOfOneBlock == false)
        }
        // Up to the start of the next line: the line break alone, whose line shows selected.
        let toNext = try #require(BlockRange(in: Self.page, from: try Self.end("Davor", 5), to: try Self.end("A", 0)))
        #expect(toNext.nodes.isEmpty && toNext.paths == [[0], [1, 0, 0]])
        let inOne = try #require(BlockRange(in: Self.page, from: try Self.end("Davor", 1), to: try Self.end("Davor", 3)))
        #expect(inOne.nodes == [Self.cut("Davor", "av")] && inOne.isTextOfOneBlock)
    }

    private static func cut(_ id: String, _ text: String) -> PMNode {
        PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
    }

    /// Between two blocks of a callout those; a selection that leaves it takes the part it runs over, one that leaves a
    /// table's cell the whole table. The page's footnotes never go with it, and two of them hold nothing in common that
    /// could.
    @Test func otherBlocksGoWholeOnceTheSelectionLeavesThem() throws {
        #expect(try Self.range("x", "y")?.paths == [[2, 0], [2, 1]])
        #expect(try Self.range("C", "x")?.paths == [[1, 2, 0], [2, 0]])
        #expect(try Self.range("C", "x")?.nodes.last == PMNode(type: "callout", content: [Self.line("x")]))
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

    /// The page is one text to iOS: a line for each block with text, one character for another block and for a line break.
    /// An integration's mention shows several characters where the engine counts one, and a place in it is one of its ends.
    /// SwiftUI counts a line's characters from the last line break on, and an empty line has none.
    @Test func linesAreCountedInTheWholeText() {
        func line(_ offsets: ClosedRange<Int>?) -> ShownLine {
            let stops = offsets.map { $0.map { ShownLine.Stop(offset: $0, x: CGFloat($0)) } } ?? []
            return ShownLine(frame: .zero, start: stops.first?.offset ?? 0, stops: stops, isRightToLeft: false)
        }
        // "ab", an empty line, "c", then "def ghi" on two lines.
        let lines = ShownLine.counted([line(0...1), line(nil), line(0...0), line(0...3), line(4...6)], in: "ab\n\nc\ndef ghi")
        #expect(lines.map(\.start) == [0, 3, 4, 6, 10])
        #expect(lines.last?.stops.map(\.offset) == [10, 11, 12])
        #expect(ShownLine.counted([line(nil), line(0...1)], in: "\nab").map(\.start) == [0, 1])
        #expect(ShownLine.counted([line(0...2), line(3...5)], in: "abcdef").map(\.start) == [0, 3])
    }

    @Test func iOSCountsThePageAsOneText() throws {
        let mention = PMNode(type: "mention", attrs: ["id": "m", "label": "Ada", "entityType": "user"])
        let document = PMNode(type: "doc", content: [
            PMNode(type: "paragraph", attrs: ["id": "p"], content: [PMNode(type: "text", text: "Hi "), mention, PMNode(type: "text", text: "!")]),
            PMNode(type: "horizontalRule"), Self.line("Ende"),
            PMNode(type: "footnotes", content: [PMNode(type: "footnote", content: [Self.line("Note")])]),
        ])
        let text = SelectionText(document) { _ in nil }
        #expect(text.string == "Hi @Ada!\n\u{FFFC}\nEnde")
        #expect(text.end(at: 5, after: false)?.offset == 3)
        #expect(text.end(at: 5, after: true)?.offset == 4)
        #expect(text.end(at: 8, after: true)?.offset == 5)
        let last = try #require(text.end(at: 13, after: true))
        #expect(last.ref.path == [2] && last.offset == 2)
        #expect(text.position(of: last, after: true) == 13)
        // Right before the divider the selection ends with the line above it, right after it, it begins with the next.
        let above = text.end(at: 9, after: true), below = text.end(at: 10, after: false)
        #expect(above?.ref.path == [0] && above?.offset == 5)
        #expect(below?.ref.path == [2] && below?.offset == 0)
        #expect(SelectionText(document, scope: [3, 0]) { _ in nil }.string == "Note")
    }

    /// The selection follows a collaborator's change, also in its own line, and ends with its blocks, or as another block
    /// is edited.
    @Test func theSelectionStaysOnItsText() throws {
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        try Self.edit([1, 1, 0], in: model)
        model.startBlockRange()
        #expect(model.blockRange?.paths == [[1, 1, 0]])
        model.selectBlocks(from: try Self.end("Davor", 2), to: try Self.end("C", 1))
        #expect(model.blockRange?.paths == [[0], [1, 0, 0], [1, 0, 1, 0, 0], [1, 0, 1, 1, 0], [1, 1, 0], [1, 2, 0]])

        let longer = PMNode(type: "paragraph", attrs: ["id": "Davor"], content: [PMNode(type: "text", text: "Kurz Davor")])
        engine.sendDocument(PMNode(type: "doc", content: [Self.line("Neu"), longer] + Self.page.children.dropFirst()))
        #expect(model.blockRange?.start.ref.path == [1] && model.blockRange?.start.offset == 7)
        #expect(model.blockRange?.end.ref.path == [2, 2, 0] && model.blockRange?.end.offset == 1)
        engine.sendDocument(PMNode(type: "doc", content: [Self.line("Neu")]))
        #expect(model.blockRange == nil && !model.selectsBlocks)

        try Self.edit([0], in: model)
        model.startBlockRange()
        model.deactivate()
        #expect(model.selectsBlocks)
        try Self.edit([0], in: model)
        #expect(!model.selectsBlocks)
    }

    /// A line counts as the engine has it, also with the invisible character older versions of the app saved for a pasted
    /// picture: a selection that went on from there into other blocks was one character off.
    @Test func anInvisibleCharacterCounts() throws {
        let model = try Self.model(FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.line("Mi\u{FFFC}lch"), Self.line("Brot")])))
        try Self.edit([0], in: model)
        model.startBlockRange(from: 4, to: 6)
        #expect(model.blockRange?.start.offset == 4 && model.blockRange?.end.offset == 6)
    }

    /// Backspace deletes the selected text in the engine and edits the line it leaves; keys typed meanwhile wait for its
    /// editor. Refused, the selection stays.
    @Test(.timeLimit(.minutes(1))) func typingTakesTheSelectionsPlace() async throws {
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        let ends = (try Self.end("Davor", 2), try Self.end("B", 1))
        model.selectBlocks(from: ends.1, to: ends.0)
        model.replaceSelection(typing: .delete)
        #expect(model.replacesSelection)
        #expect(await until { !model.replacesSelection })
        #expect(engine.rangeEdits.map(\.edit) == [.delete])
        #expect(engine.rangeEdits.first?.start.target == .id("Davor", path: [0]) && engine.rangeEdits.first?.start.offset == 2)
        #expect(engine.rangeEdits.first?.end.target == .id("B", path: [1, 1, 0]) && engine.rangeEdits.first?.end.offset == 1)
        #expect(model.selectsBlocks && model.active == nil)

        engine.editsRange = { _ in
            engine.document = PMNode(type: "doc", content: [Self.cut("Davor", "Da"), Self.line("Danach")])
            return .done(from: EngineCursor(path: [0], offset: 2), to: EngineCursor(path: [0], offset: 2))
        }
        model.replaceSelection(typing: .text("x"))
        model.replaceSelection(typing: .text("y"))
        #expect(await until { !model.replacesSelection })
        #expect(engine.rangeEdits.count == 2)
        #expect(!model.selectsBlocks && model.active?.ref.path == [0])
    }

    /// A format goes to the engine with the selection as it is, which stays on the text afterwards, where it then is.
    @Test(.timeLimit(.minutes(1))) func formatsKeepTheSelection() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.line("Eins"), Self.line("Zwei")]))
        let model = try Self.model(engine)
        func ref(_ index: Int) -> NodeRef { NodeRef(path: [index], node: model.document.children[index]) }
        model.selectBlocks(from: .init(ref: ref(0), offset: 1), to: .init(ref: ref(1), offset: 3))
        engine.selectionState = RangeState(marks: [PMMark(type: "bold")], align: nil, kinds: ["bulletList"])
        engine.editsRange = { _ in
            engine.document = PMNode(type: "doc", content: [Self.list(Self.item(Self.line("Eins")), Self.item(Self.line("Zwei")))])
            return .done(from: EngineCursor(path: [0, 0, 0], offset: 1), to: EngineCursor(path: [0, 1, 0], offset: 3))
        }
        model.formatSelection(.convert("bulletList"))
        #expect(await until { model.blockRange?.paths == [[0, 0, 0], [0, 1, 0]] })
        #expect(engine.rangeEdits.map(\.edit) == [.convert("bulletList")])
        #expect(model.blockRange?.start.offset == 1 && model.blockRange?.end.offset == 3)
        #expect(await until { model.selectionHas("bold") })
        #expect(!model.selectionHas("italic"))
    }

    /// A collaborator types before the selection while its edit is on its way: the edit, refused here, goes to the text
    /// selected, which stays selected.
    @Test(.timeLimit(.minutes(1))) func anEditFollowsTheTextItWasMadeOn() async throws {
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        model.selectBlocks(from: try Self.end("Davor", 2), to: try Self.end("B", 1))
        let longer = PMNode(type: "paragraph", attrs: ["id": "Davor"], content: [PMNode(type: "text", text: "Kurz Davor")])
        engine.whileReading = {
            engine.whileReading = nil
            engine.sendDocument(PMNode(type: "doc", content: [longer] + Self.page.children.dropFirst()))
        }
        model.replaceSelection(typing: .delete)
        #expect(await until { !model.replacesSelection })
        #expect(engine.rangeEdits.first?.start.offset == 7 && model.blockRange?.start.offset == 7)
    }

    /// Left while a format is on its way, the selection doesn't come back with it.
    @Test(.timeLimit(.minutes(1))) func aSelectionLeftStaysAway() async throws {
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        model.selectBlocks(from: try Self.end("Davor", 2), to: try Self.end("B", 1))
        var isDone = false
        engine.editsRange = { _ in
            model.deselectBlock()
            isDone = true
            return .done(from: EngineCursor(path: [0], offset: 2), to: EngineCursor(path: [1, 1, 0], offset: 1))
        }
        model.formatSelection(.toggleMark("bold"))
        #expect(await until { isDone })
        try await Task.sleep(for: .milliseconds(100))
        #expect(!model.selectsBlocks)
    }

    /// A comment quotes the selection without the blocks that have no text, and a line break alone leaves the clipboard.
    @Test func whatHasNoTextIsNeitherQuotedNorCopied() throws {
        let document = PMNode(type: "doc", content: [Self.line("Eins"), PMNode(type: "horizontalRule"), Self.line("Zwei")])
        let model = try Self.model(FakeDocumentEngine(document: document)), view = PageSelectionView(model: model)
        model.selectionView = view
        func end(_ index: Int, _ offset: Int?) -> BlockRange.End { .init(ref: NodeRef(path: [index], node: document.children[index]), offset: offset) }
        model.selectBlocks(from: end(0, 1), to: end(2, 2))
        #expect(view.selectedText == "ins\n\u{FFFC}\nZw" && model.selectedBlocksText == "ins\nZw")
        model.selectBlocks(from: end(1, nil), to: end(1, nil))
        #expect(model.selectedBlocksText == "")

        let lines = PMNode(type: "doc", content: [Self.line("Eins"), Self.line("Zwei")])
        let other = try Self.model(FakeDocumentEngine(document: lines))
        other.selectBlocks(from: .init(ref: NodeRef(path: [0], node: lines.children[0]), offset: 4), to: .init(ref: NodeRef(path: [1], node: lines.children[1]), offset: 0))
        let copies = UIPasteboard.general.changeCount
        other.copyBlockRange()
        #expect(other.selectsBlocks && UIPasteboard.general.changeCount == copies)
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

    /// Blocks copied on a newer server's page don't go to one whose web editor would delete them, however deep the unknown
    /// one is, and the app says why. Pasted over selected text, they leave it. Copied on the same server, or of a
    /// type the page holds, they go.
    @Test(.timeLimit(.minutes(1))) func blocksTheServerDoesNotKnowAreNotPasted() async throws {
        let box = PMNode(type: "callout", content: [Self.line("Oben"), PMNode(type: "cloudFile")])
        let engine = FakeDocumentEngine(document: Self.page)
        let model = try Self.model(engine)
        model.dependencies.unknownTypes = ["cloudFile"]

        try Self.edit([0], in: model)
        #expect(model.pasteBlocks([box]))
        #expect(model.errorMessage != nil)
        #expect(engine.inserted.isEmpty && engine.replacedWith.isEmpty)

        let holding = try Self.model(FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.line("A"), box])))
        holding.dependencies.unknownTypes = ["cloudFile", "date"]
        #expect(!holding.refusesBlocks([box], from: nil) && holding.dependencies.unknownTypes == ["date"])

        let selecting = try Self.model(engine), view = PageSelectionView(model: selecting)
        selecting.dependencies.unknownTypes = ["cloudFile"]
        selecting.selectBlocks(from: try Self.end("Davor", 2), to: try Self.end("B", 1))
        let server = URL(string: "https://docs.example.com")
        selecting.dependencies.serverURL = server
        BlockClipboard.copy([box], from: URL(string: "https://newer.example.com"))
        view.paste(nil)
        #expect(selecting.errorMessage != nil && selecting.selectsBlocks && !selecting.replacesSelection)

        BlockClipboard.copy([box], from: server)
        #expect(BlockClipboard.copied?.blocks == [box].compactMap(BlockClipboard.forCopy) && BlockClipboard.copied?.server == server)
        view.paste(nil)
        #expect(selecting.replacesSelection)
        #expect(await until { !selecting.replacesSelection })
        #expect(engine.rangeEdits.map(\.edit) == [.delete])
    }

    /// A copy of an HTML block, also inside another block, is marked as waiting for HTML of its own where the page holds the
    /// first one; the rest stays. One that was cut is pasted as it was, also if the page still has a copy of it.
    @Test(.timeLimit(.minutes(1))) func copiedHTMLBlockIsMarked() async throws {
        let html = PMNode(type: "htmlBlock", attrs: ["htmlBlockId": "a", "revision": 3, "height": 240])
        let callout = PMNode(type: "callout", content: [Self.line("Oben"), html])
        let copied = try #require(BlockClipboard.forCopy(callout))
        #expect(copied.children.last == html)

        func pasted(on document: PMNode) async throws -> PMNode? {
            let engine = FakeDocumentEngine(document: document)
            let model = try Self.model(engine)
            try Self.edit([0], in: model)
            #expect(model.pasteBlocks([copied]))
            #expect(await until { !engine.inserted.isEmpty })
            return engine.inserted.first?.node.children.last
        }
        #expect(try await pasted(on: PMNode(type: "doc", content: [Self.line("A")])) == html)
        let copy = try #require(try await pasted(on: PMNode(type: "doc", content: [Self.line("A"), callout])))
        #expect(copy.string("copyToken")?.isEmpty == false)
        #expect(copy.string("htmlBlockId") == "a" && copy.int("revision") == 3 && copy.int("height") == 240)
        #expect(try await pasted(on: PMNode(type: "doc", content: [Self.line("A"), copy])) == html)
        #expect(copy.markingHTMLCopies(on: PMNode(type: "doc")).string("copyToken") != copy.string("copyToken"))
    }

    /// Docmost 0.99's web editor deletes a cell whose widths have a gap: a copied table has 0 there.
    @Test func copiedTableHasNoGapsInItsWidths() {
        func table(_ gap: JSONValue) -> PMNode {
            PMNode(type: "table", content: [PMNode(type: "tableRow", content: [
                PMNode(type: "tableCell", attrs: ["colspan": 3, "colwidth": .array([155, gap, 120])]),
                PMNode(type: "tableCell", attrs: ["colwidth": .null]),
            ])])
        }
        #expect(table(.null).strippingIds() == table(0))
    }
}
