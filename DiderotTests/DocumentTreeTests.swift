import Testing
import DocmostKit
@testable import Diderot

/// Finding a block in the app's copy of the page (`PMNode.locate`), as the engine finds it (`locate` in
/// Engine/src/steps.ts).
struct DocumentTreeTests {
    private static func paragraph(_ id: String, _ text: String) -> PMNode {
        PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
    }

    /// An id found twice (a synced block unsynced on the web keeps its source's ids) counts only where the app saw the
    /// block: the first could be the source, and an edit there shows on every page that embeds it.
    @Test func anIdFoundTwiceCountsOnlyWhereTheAppSawIt() {
        let page = PMNode(type: "doc", content: [
            PMNode(type: "transclusionSource", attrs: ["id": "s"], content: [Self.paragraph("a", "Quelle")]),
            Self.paragraph("a", "Kopie"),
        ])
        #expect(page.locate(NodeRef(path: [1], id: "a"))?.node.plainText == "Kopie")
        #expect(page.locate(NodeRef(path: [0, 0], id: "a"))?.node.plainText == "Quelle")
        #expect(page.locate(NodeRef(path: [2], id: "a")) == nil)
    }

    /// An id found once finds its block where it is now, also after it moved.
    @Test func anIdFoundOnceFollowsItsBlock() {
        let page = PMNode(type: "doc", content: [Self.paragraph("z", "Neu"), Self.paragraph("b", "B")])
        #expect(page.locate(NodeRef(path: [0], id: "b"))?.path == [1])
        #expect(page.locate(NodeRef(path: [0], id: "x")) == nil)
    }

    /// The keyboard bar's blocks around the cursor, the nearest first: a list nested in a list is one list block, a list
    /// in a toggle is that list and the toggle.
    @Test func theBarOffersTheBlocksAroundTheCursor() {
        let line = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "x")])
        func item(_ content: [PMNode]) -> PMNode { PMNode(type: "listItem", content: content) }
        let lists = PMNode(type: "bulletList", content: [item([line, PMNode(type: "orderedList", content: [item([line])])])])
        let toggle = PMNode(type: "details", content: [
            PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "T")]),
            PMNode(type: "detailsContent", content: [lists]),
        ])
        let table = PMNode(type: "table", content: [PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: [line])])])
        let tab = PMNode(type: "tab", content: [PMNode(type: "tabLabel"), PMNode(type: "tabPanel", content: [table])])
        let page = PMNode(type: "doc", content: [
            toggle, PMNode(type: "blockquote", content: [line]), line, PMNode(type: "callout", content: [line]),
            PMNode(type: "columns", content: [PMNode(type: "column", content: [PMNode(type: "tabs", content: [tab])])]),
        ])
        // The nested item's line: toggle, its content, the list, its item, the nested list, its item, the line.
        #expect(page.barContainers(of: [0, 1, 0, 0, 1, 0, 0]) == [[0, 1, 0], [0]])
        #expect(page.barContainers(of: [0, 0]) == [[0]])
        #expect(page.barContainers(of: [1, 0]) == [[1]])
        #expect(page.barContainers(of: [2]).isEmpty)
        #expect(page.barContainers(of: [3, 0]) == [[3]])
        // A cell's line in a tab in a column: the table, the tabs, the columns.
        #expect(page.barContainers(of: [4, 0, 0, 0, 1, 0, 0, 0, 0]) == [[4, 0, 0, 0, 1, 0], [4, 0, 0], [4]])

        // Without a line for the cursor their actions are in the menu of a block in them: columns with only images.
        let images = PMNode(type: "columns", content: [PMNode(type: "column", content: [PMNode(type: "image")])])
        #expect(!images.holdsCursor)
        #expect(page.node(at: [4])?.holdsCursor == true)
        #expect(PMNode(type: "callout", content: [PMNode(type: "image"), PMNode(type: "codeBlock")]).holdsCursor)
    }
}
