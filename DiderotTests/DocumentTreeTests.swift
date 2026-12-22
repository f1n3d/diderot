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

    private static let empty = PMNode(type: "paragraph")
    private static let line = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "x")])

    private static func toggle(_ title: String?, _ content: PMNode...) -> PMNode {
        PMNode(type: "details", attrs: ["open": true], content: [
            PMNode(type: "detailsSummary", content: title.map { [PMNode(type: "text", text: $0)] }),
            PMNode(type: "detailsContent", content: content),
        ])
    }

    private static func columns(_ each: [PMNode]...) -> PMNode {
        PMNode(type: "columns", content: each.map { PMNode(type: "column", content: $0) })
    }

    private static func tabs(_ each: [PMNode]...) -> PMNode {
        PMNode(type: "tabs", content: each.map { content in
            PMNode(type: "tab", content: [
                PMNode(type: "tabLabel", content: [PMNode(type: "text", text: "Tab")]), PMNode(type: "tabPanel", content: content),
            ])
        })
    }

    /// The bar's trash takes the line with the cursor, or the block around it where an empty line would only come back in
    /// its place: the trash did nothing then.
    @Test func theTrashTakesTheBlockAroundALineThatCantGoAlone() {
        let empty = Self.empty, line = Self.line
        let table = PMNode(type: "table", content: [PMNode(type: "tableRow", content: [
            PMNode(type: "tableHeader", content: [empty]), PMNode(type: "tableCell", content: [line]),
        ])])
        let list = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [empty])])
        let page = PMNode(type: "doc", content: [
            Self.toggle(nil, empty), Self.toggle("T", empty), PMNode(type: "callout", content: [line]),
            PMNode(type: "callout", content: [empty, line]), Self.columns([empty], [line]), Self.columns([empty, empty], [line]),
            Self.tabs([line], [empty]), table, PMNode(type: "transclusionSource", content: [empty]),
            Self.columns([PMNode(type: "codeBlock")], [list]), empty,
        ])
        func trash(_ path: [Int], isEmpty: Bool = true) -> [Int]? { page.trashPath(for: path, isEmpty: isEmpty) }
        // A toggle for its title, with text or not, and for its content's only line if it has no title.
        #expect(trash([0, 0]) == [0])
        #expect(trash([1, 0], isEmpty: false) == [1])
        #expect(trash([0, 1, 0]) == [0])
        #expect(trash([1, 1, 0]) == [1, 1, 0])
        // A callout for its only line.
        #expect(trash([2, 0], isEmpty: false) == [2])
        #expect(trash([3, 0]) == [3, 0])
        // Columns, tabs, a table and a synced block for an empty line that is all there is in its place; text goes alone.
        #expect(trash([4, 0, 0]) == [4])
        #expect(trash([4, 1, 0], isEmpty: false) == [4, 1, 0])
        #expect(trash([5, 0, 1]) == [5, 0, 1])
        #expect(trash([6, 1, 1, 0]) == [6])
        #expect(trash([7, 0, 0, 0]) == [7])
        #expect(trash([7, 0, 1, 0], isEmpty: false) == [7, 0, 1, 0])
        #expect(trash([8, 0]) == [8])
        // Code goes alone, and so does a list's line, whose list goes with it (`remove` in Engine/src/steps.ts).
        #expect(trash([9, 0, 0]) == [9, 0, 0])
        #expect(trash([9, 1, 0, 0, 0]) == [9, 1, 0, 0, 0])
        #expect(trash([10]) == [10])
        // Nothing would go: the page's only line, empty.
        #expect(PMNode(type: "doc", content: [empty]).trashPath(for: [0], isEmpty: true) == nil)
        #expect(PMNode(type: "doc", content: [line]).trashPath(for: [0], isEmpty: false) == [0])
    }

    /// Backspace goes into the last of the columns and the first of the tabs right before a line, and to a toggle's title
    /// from its content also in a column. It went past them to the text before, whose letters the next Backspace took.
    @Test func theTextBeforeIsAlsoInColumnsAndTabs() {
        let line = Self.line, page = PMNode(type: "doc", content: [
            line, Self.columns([line], [line, line]), line, Self.tabs([line], [line]), line,
            Self.columns([Self.toggle("T", line)], [line]), Self.tabs([line], [line, line]),
        ])
        #expect(page.lastTextBlock(before: [2])?.path == [1, 1, 1])
        #expect(page.lastTextBlock(before: [1, 1, 1])?.path == [1, 1, 0])
        #expect(page.lastTextBlock(before: [4])?.path == [3, 0, 1, 0])
        #expect(page.lastTextBlock(before: [5, 0, 0, 1, 0])?.path == [5, 0, 0, 0])
        #expect(page.lastTextBlock(before: [6, 1, 1, 1])?.path == [6, 1, 1, 0])
        // The first line of a tab: the one before the tabs' block, not one in a tab that doesn't show.
        #expect(page.lastTextBlock(before: [6, 1, 1, 0])?.path == [5, 1, 0])
    }
}
