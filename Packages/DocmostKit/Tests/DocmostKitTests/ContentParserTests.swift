import Foundation
import Testing
@testable import DocmostKit

/// Tests on `Tests/DocmostKitTests/Fixtures`; Tools/seed-fixtures.py imports `fixture-*.json` into the dev instance.
struct ContentParserTests {
    /// Comments show what the web's comment editor makes: an image, PDF or formula in a crafted comment shows as
    /// unsupported and loads nothing, text, lists, quotes and code stay, and Mermaid stays its source.
    @Test func commentsShowOnlyWhatTheCommentEditorMakes() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"type": "doc", "content": [
          {"type": "paragraph", "content": [{"type": "text", "text": "Hallo"}]},
          {"type": "image", "attrs": {"src": "https://tracker.example.com/p.png"}},
          {"type": "pdf", "attrs": {"src": "https://example.com/huge.pdf"}},
          {"type": "mathBlock", "attrs": {"text": "x^2"}},
          {"type": "bulletList", "content": [{"type": "listItem", "content": [{"type": "image", "attrs": {"src": "https://t.example.com/i.png"}}]}]},
          {"type": "codeBlock", "attrs": {"language": "mermaid"}, "content": [{"type": "text", "text": "graph TD"}]}
        ]}
        """#.utf8))
        let kinds = ContentDocument(commentJSON: json).blocks.map(\.kind)
        guard kinds.count == 6, case .paragraph = kinds[0], case .unknown(let image, _) = kinds[1], case .unknown = kinds[2],
              case .unknown = kinds[3], case .bulletList(let items) = kinds[4], case .codeBlock(let language, let code) = kinds[5]
        else { Issue.record("unexpected kinds: \(kinds)"); return }
        #expect(image == "image")
        guard case .unknown = items.first?.blocks.first?.kind else { Issue.record("an image in a list item stays unsupported"); return }
        #expect(language == nil && code == "graph TD")
    }

    /// Crafted numbers stay in bounds: a list's start near Int.max numbers from 1 (browsers count lists in 32 bits), a
    /// huge colspan or rowspan spans 1,000, widths such as "nan%" are no width, and an image's aspect ratio outside 1:20
    /// to 20:1 is none. They trapped or took the app's memory, or gave a placeholder no height it could take.
    @Test func craftedNumbersStayInBounds() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"type": "doc", "content": [
          {"type": "orderedList", "attrs": {"start": 9223372036854775000}, "content": [
            {"type": "listItem", "content": [{"type": "paragraph"}]}, {"type": "listItem", "content": [{"type": "paragraph"}]}]},
          {"type": "table", "content": [{"type": "tableRow", "content": [
            {"type": "tableCell", "attrs": {"colspan": 5e18, "rowspan": 5e18}, "content": [{"type": "paragraph"}]}]}]}
        ]}
        """#.utf8))
        let doc = ContentDocument(json: json)
        guard case .orderedList(let items) = doc.blocks[0].kind else { Issue.record("expected ordered list"); return }
        #expect(items.map(\.number) == [1, 2])
        guard case .table(let table) = doc.blocks[1].kind else { Issue.record("expected table"); return }
        #expect(table.rows.first?.cells.first?.colspan == 1_000)
        #expect(table.rows.first?.cells.first?.rowspan == 1_000)
        #expect(ContentParser.listStart(of: PMNode(type: "orderedList", attrs: ["start": -3])) == -3)
        for text in ["nan%", "nan", "-inf", "inf%"] {
            #expect(Length(json: .string(text)) == nil, "\(text)")
        }
        #expect(Length(json: .string("50%")) == .percent(50))
        #expect(Length(json: .number(240)) == .points(240))
        func aspectRatio(_ ratio: Double) -> Double? {
            let image = ContentParser.parse(PMNode(type: "doc", content: [PMNode(type: "image", attrs: ["aspectRatio": .number(ratio)])]))
            guard case .image(let block) = image.blocks.first?.kind else { Issue.record("expected image"); return nil }
            return block.aspectRatio
        }
        for ratio in [0, -1, 1e-300, 0.01, 21, 1e300] {
            #expect(aspectRatio(ratio) == nil, "\(ratio)")
        }
        #expect([0.05, 1.5, 20].map(aspectRatio) == [0.05, 1.5, 20])
    }

    /// Blocks deeper than `maxDepth` show as `.tooDeep`, those above them as they are, and unknown inline nodes as deep
    /// show their content: the parser and the block views go a level deeper in the stack per level, and ran out of it
    /// (code review R35).
    @Test func deepContentShowsDownToMaxDepth() {
        var node = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Innermost")])
        for _ in 0..<40 { node = PMNode(type: "blockquote", content: [node]) }
        var block = ContentParser.parse(PMNode(type: "doc", content: [node])).blocks.first
        var depth = 1
        while case .blockquote(let blocks) = block?.kind {
            block = blocks.first
            depth += 1
        }
        #expect(depth == ContentParser.maxDepth + 1)
        #expect(block?.kind == .tooDeep)

        func inlines(_ levels: Int) -> [Inline] {
            var inline = PMNode(type: "text", text: "Innermost")
            for _ in 0..<levels { inline = PMNode(type: "crafted", content: [inline]) }
            return ContentParser.inlines(of: PMNode(type: "paragraph", content: [inline]))
        }
        #expect(inlines(ContentParser.maxDepth - 1).plainText == "Innermost")
        #expect(inlines(ContentParser.maxDepth) == [.unknown(type: "crafted")])
    }

    private func document(_ fixture: String) throws -> ContentDocument {
        let data = try TestSupport.fixture(fixture)
        let json = try JSONDecoder().decode(JSONValue.self, from: data)
        return ContentDocument(json: json["content"] ?? json["data"]?["content"])
    }

    @Test func parsesRealPageFromDev() throws {
        let doc = try document("page-info")
        #expect(doc.blocks.count == 5)
        guard case .heading(let level, let text) = doc.blocks[0].kind else { Issue.record("expected heading"); return }
        #expect(level == 1)
        #expect(text.plainText == "Handbuch – Abschnitt 1.1")
        guard case .bulletList(let items) = doc.blocks[3].kind else { Issue.record("expected bullet list"); return }
        #expect(items.count == 3)
        #expect(items[1].blocks.first?.plainText == "Zweiter Punkt mit fett und kursiv")
        guard case .blockquote(let quoted) = doc.blocks[4].kind else { Issue.record("expected blockquote"); return }
        #expect(quoted.first?.plainText == "Ein Zitat zum Abschluss.")
        // Real pages carry UniqueID attributes; nodes without one (here bulletList, blockquote) get path IDs.
        #expect(doc.blocks.map(\.id) == ["snsmuxjtbagy", "ifkedjfkipic", "nabcvqgtgina", "p3", "p4"])
    }

    @Test func textAndMarks() throws {
        let doc = try document("fixture-text-and-marks")
        #expect(doc.blocks.count == 15)
        #expect(doc.anchors["fixtureheadone"] == "fixtureheadone")
        #expect(doc.anchors["fixtureheadtwo"] == "fixtureheadtwo")

        guard case .paragraph(let marks) = doc.blocks[1].kind else { Issue.record("expected paragraph"); return }
        let styles = marks.inlines.compactMap { inline -> InlineStyle? in
            if case .text(_, let style) = inline { return style }
            return nil
        }
        #expect(styles.contains { $0.bold })
        #expect(styles.contains { $0.italic })
        #expect(styles.contains { $0.underline })
        #expect(styles.contains { $0.strike })
        #expect(styles.contains { $0.code })
        #expect(styles.contains { $0.subscript })
        #expect(styles.contains { $0.superscript })
        #expect(marks.plainText.hasPrefix("Plain text with bold, italic"))

        guard case .paragraph(let combined) = doc.blocks[3].kind else { Issue.record("expected paragraph"); return }
        let combinedStyles = combined.inlines.compactMap { inline -> InlineStyle? in
            if case .text(_, let style) = inline { return style }
            return nil
        }
        #expect(combinedStyles.contains { $0.bold && $0.italic })
        #expect(combinedStyles.contains { $0.highlight?.colorName == "yellow" })
        #expect(combinedStyles.contains { $0.textColor == "#e03131" })
        #expect(combinedStyles.contains { $0.comment?.resolved == false })

        guard case .paragraph(let links) = doc.blocks[5].kind else { Issue.record("expected paragraph"); return }
        let linkStyles = links.inlines.compactMap { inline -> Link? in
            if case .text(_, let style) = inline { return style.link }
            return nil
        }
        #expect(linkStyles.map(\.href) == ["https://docmost.com", "/s/demo/p/{{PAGE_SLUG}}", "#fixtureheadtwo"])

        guard case .paragraph(let atoms) = doc.blocks[6].kind else { Issue.record("expected paragraph"); return }
        let mentions = atoms.inlines.compactMap { inline -> Mention? in
            if case .mention(let mention) = inline { return mention }
            return nil
        }
        #expect(mentions.map(\.entityType) == [.user, .page])
        #expect(atoms.inlines.contains(.status(text: "Blocked", color: "red")))
        #expect(atoms.inlines.contains(.mathInline("E = mc^2")))

        guard case .paragraph(let broken) = doc.blocks[7].kind else { Issue.record("expected paragraph"); return }
        #expect(broken.inlines.contains(.hardBreak))
        #expect(broken.plainText == "Line one\nline two after a hard break.")

        guard case .paragraph(let centered) = doc.blocks[8].kind else { Issue.record("expected paragraph"); return }
        #expect(centered.align == .center)
        guard case .paragraph(let indented) = doc.blocks[11].kind else { Issue.record("expected paragraph"); return }
        #expect(indented.indent == 2)
        guard case .paragraph(let empty) = doc.blocks[13].kind else { Issue.record("expected paragraph"); return }
        #expect(empty.inlines.isEmpty)
        // Blocks without an `id` get path IDs.
        #expect(doc.blocks[13].id == "p13")
    }

    @Test func lists() throws {
        let doc = try document("fixture-lists")
        guard case .bulletList(let bullets) = doc.blocks[1].kind else { Issue.record("expected bullet list"); return }
        #expect(bullets.count == 3)
        #expect(bullets[1].blocks.count == 2)
        guard case .bulletList(let nested) = bullets[1].blocks[1].kind else { Issue.record("expected nested list"); return }
        #expect(nested.count == 2)
        guard case .bulletList(let third) = nested[1].blocks[1].kind else { Issue.record("expected level 3"); return }
        #expect(third.first?.blocks.first?.plainText == "Nested level 3")
        #expect(bullets[2].blocks.count == 2)

        guard case .orderedList(let ordered) = doc.blocks[3].kind else { Issue.record("expected ordered list"); return }
        #expect(ordered.map(\.number) == [1, 2, 3])
        guard case .orderedList(let fromTen) = doc.blocks[5].kind else { Issue.record("expected ordered list"); return }
        #expect(fromTen.map(\.number) == [10, 11])

        guard case .taskList(let tasks) = doc.blocks[7].kind else { Issue.record("expected task list"); return }
        #expect(tasks.map(\.checked) == [true, false, false])
        guard case .taskList(let nestedTasks) = tasks[1].blocks[1].kind else { Issue.record("expected nested tasks"); return }
        #expect(nestedTasks.map(\.checked) == [false, true])

        guard case .bulletList(let mixed) = doc.blocks[9].kind else { Issue.record("expected mixed list"); return }
        let kinds = mixed[0].blocks.map { block -> String in
            switch block.kind {
            case .paragraph: return "paragraph"
            case .orderedList: return "orderedList"
            case .blockquote: return "blockquote"
            case .codeBlock: return "codeBlock"
            default: return "other"
            }
        }
        #expect(kinds == ["paragraph", "orderedList", "blockquote", "codeBlock"])
    }

    @Test func blocks() throws {
        let doc = try document("fixture-blocks")
        guard case .blockquote(let quote) = doc.blocks[1].kind else { Issue.record("expected blockquote"); return }
        #expect(quote.count == 3)

        let codeBlocks = doc.blocks.compactMap { block -> (String?, String)? in
            if case .codeBlock(let language, let code) = block.kind { return (language, code) }
            return nil
        }
        // The fifth code block ("text") sits inside the toggle block, not at the top level.
        #expect(codeBlocks.map(\.0) == ["swift", "json", nil, "mermaid"])
        #expect(codeBlocks[0].1.hasPrefix("struct Greeter {\n    let name: String"))

        let callouts = doc.blocks.compactMap { block -> (CalloutKind, String?)? in
            if case .callout(let kind, let icon, _) = block.kind { return (kind, icon) }
            return nil
        }
        #expect(callouts.map(\.0) == CalloutKind.allCases)
        #expect(callouts.last?.1 == "🔥")
        #expect(callouts.first?.1 == nil)

        let details = doc.blocks.compactMap { block -> (Bool, String, Int)? in
            if case .details(let open, let summary, let content) = block.kind { return (open, summary.plainText, content.count) }
            return nil
        }
        #expect(details.map(\.0) == [true, false])
        #expect(details.map(\.1) == ["Open toggle summary", "Closed toggle summary"])
        #expect(details.map(\.2) == [1, 2])

        #expect(doc.blocks.contains { if case .horizontalRule = $0.kind { return true } else { return false } })
        #expect(doc.blocks.contains { if case .pageBreak = $0.kind { return true } else { return false } })
        #expect(doc.blocks.contains { if case .mathBlock(let latex) = $0.kind { return latex.hasPrefix("\\int_0") } else { return false } })
    }

    @Test func tablesAndColumns() throws {
        let doc = try document("fixture-tables-and-columns")
        guard case .table(let simple) = doc.blocks[1].kind else { Issue.record("expected table"); return }
        #expect(simple.rows.count == 3)
        #expect(simple.columnCount == 3)
        #expect(simple.rows[0].cells.allSatisfy { $0.isHeader })
        #expect(simple.rows[1].cells[2].backgroundColorName == "green")

        guard case .table(let merged) = doc.blocks[3].kind else { Issue.record("expected table"); return }
        #expect(merged.rows[0].cells[0].colspan == 2)
        #expect(merged.rows[0].cells.map(\.rowspan) == [1, 2])
        #expect(merged.rows[0].cells[0].colwidth == [150, 150])
        #expect(merged.columnCount == 3)

        guard case .columns(let columns, let weights) = doc.blocks[5].kind else { Issue.record("expected columns"); return }
        #expect(columns.count == 2)
        #expect(columns[1].count == 2)
        #expect(weights == [1, 1])
        // Width shares reach the reader too (layout "three_left_wide", widths 2/1/1).
        guard case .columns(let three, let threeWeights) = doc.blocks[7].kind else { Issue.record("expected columns"); return }
        #expect(three.count == 3)
        #expect(threeWeights == [2, 1, 1])
    }

    @Test func media() throws {
        // Like Tools/seed-fixtures.py, put a number in place of the quoted size placeholder.
        let text = try String(decoding: TestSupport.fixture("fixture-media"), as: UTF8.self)
            .replacingOccurrences(of: "\"{{FILE_SIZE}}\"", with: "41")
        let doc = ContentDocument(json: try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))["content"])

        let images = doc.blocks.compactMap { block -> ImageBlock? in
            if case .image(let image) = block.kind { return image }
            return nil
        }
        #expect(images.map(\.src) == ["{{IMAGE_SRC}}", "{{IMAGE_SRC}}", "{{IMAGE_SRC}}", "/api/files/00000000-0000-0000-0000-000000000000/missing.png"])
        #expect(images.map(\.alt) == ["Gradient test image", nil, nil, nil])
        #expect(images.map(\.width) == [nil, .points(240), .percent(50), .points(200)])
        #expect(images.map(\.aspectRatio) == [nil, 1.5, 1.5, 1])
        #expect(images.map(\.align) == [.center, .left, .right, .center])

        let media = doc.blocks.compactMap { block -> MediaBlock? in
            if case .media(let media) = block.kind { return media }
            return nil
        }
        try #require(media.map(\.kind) == [.attachment, .embed, .youtube, .embed, .video, .audio, .pdf, .drawio, .excalidraw])
        // `url` stands in for a missing `src`, `title` for a missing `name`.
        #expect(media[0].src == "{{FILE_URL}}")
        #expect(media[4].src == "/api/files/00000000-0000-0000-0000-000000000001/clip.mp4")
        #expect(media.map(\.name) == ["notes.txt", nil, nil, nil, nil, nil, "manual.pdf", "Architecture", "Sketch"])
        #expect(media.map(\.size) == [41, nil, nil, nil, nil, nil, nil, nil, nil])
        #expect(media[0].attachmentId == "{{FILE_ID}}")
        #expect(media[4].attachmentId == "00000000-0000-0000-0000-000000000001")
        #expect(media.map(\.provider) == [nil, "youtube", nil, "figma", nil, nil, nil, nil, nil])
        #expect(media.map(\.isUploading) == Array(repeating: false, count: 9))
        // The video's and the diagrams' width and alignment: the app places them as the web does.
        #expect(media[4].width == .points(640) && media[7].width == .points(640) && media[8].width == .points(640))
        #expect(media.map(\.align) == [.center, .center, .center, .center, .center, .center, .center, .center, .center])
        #expect(media.allSatisfy { $0.alt == nil })
    }

    /// A file a collaborator is still uploading: the web puts its node in without the file and with a `placeholder`
    /// (the name in it, or for an attachment in `name`), then sets `src` or `url` and drops the placeholder. A node
    /// without its file and without a placeholder is no upload, nor one whose file has come.
    @Test func uploadsInProgress() throws {
        let json: JSONValue = ["type": "doc", "content": [
            ["type": "pdf", "attrs": ["src": "", "placeholder": ["id": "u1", "name": "report.pdf"]]],
            ["type": "video", "attrs": ["src": "", "placeholder": ["id": "u2", "name": "clip.mov"]]],
            ["type": "audio", "attrs": ["src": "", "placeholder": ["id": "u3"]]],
            ["type": "attachment", "attrs": ["url": "", "name": "notes.txt", "size": 41, "placeholder": ["id": "u4"]]],
            ["type": "pdf", "attrs": ["src": "", "placeholder": .null]],
            ["type": "pdf", "attrs": ["src": "/api/files/f/manual.pdf", "name": "manual.pdf", "placeholder": .null]],
            ["type": "video", "attrs": ["src": "/api/files/f/clip.mov"]],
        ]]
        let media = ContentDocument(json: json).blocks.compactMap { block -> MediaBlock? in
            if case .media(let media) = block.kind { return media }
            return nil
        }
        try #require(media.count == 7)
        #expect(media.map(\.isUploading) == [true, true, true, true, false, false, false])
        #expect(media.map(\.name) == ["report.pdf", "clip.mov", nil, "notes.txt", nil, "manual.pdf", nil])
        #expect(media[3].size == 41)
    }

    @Test func advancedNodesAndFallbacks() throws {
        let doc = try document("fixture-advanced")
        #expect(doc.footnotes.count == 2)
        #expect(doc.anchors["fixturefnone"] == "fn:1")
        #expect(doc.anchors["fixturefntwo"] == "fn:2")
        #expect(!doc.blocks.contains { if case .unknown(let type, _) = $0.kind { return type == "footnotes" } else { return false } })

        guard case .paragraph(let refs) = doc.blocks[1].kind else { Issue.record("expected paragraph"); return }
        #expect(refs.inlines.contains(.footnoteReference(number: "1", dataId: "fixturefnone")))

        #expect(doc.blocks.contains { if case .subpages = $0.kind { return true } else { return false } })
        #expect(doc.anchors["fixturesyncsrc"] == "fixturesyncsrc")
        #expect(doc.blocks.contains {
            if case .transclusionReference(let source, let id) = $0.kind { return source == "{{SELF_ID}}" && id == "fixturesyncsrc" }
            return false
        })

        guard case .unknown(let type, let children) = doc.blocks[9].kind else { Issue.record("expected unknown block"); return }
        #expect(type == "fancyWidget")
        #expect(children.first?.plainText == "Children of an unknown block type should still render.")

        guard case .paragraph(let inlineUnknown) = doc.blocks[10].kind else { Issue.record("expected paragraph"); return }
        #expect(inlineUnknown.inlines.contains(.unknown(type: "sparkle")))
        #expect(inlineUnknown.plainText == "Unknown inline atom here:  end.")
    }

    /// Docmost 0.97: tabs (ids missing or taken get one from their position), integration links, sorted sub-pages.
    @Test func docmost097Content() {
        func tab(_ label: String, _ id: String?, _ text: String) -> JSONValue {
            var tab: [String: JSONValue] = ["type": "tab", "content": [
                ["type": "tabLabel", "content": label.isEmpty ? [] : [["type": "text", "text": .string(label)]]],
                ["type": "tabPanel", "content": [["type": "paragraph", "content": [["type": "text", "text": .string(text)]]]]],
            ]]
            if let id { tab["attrs"] = ["id": .string(id)] }
            return .object(tab)
        }
        let github = "https://github.com/o/r/issues/1"
        let json: JSONValue = ["type": "doc", "content": [
            ["type": "tabs", "content": [tab("One", "ta", "first"), tab("", nil, "second"), tab("Three", "ta", "third")]],
            ["type": "integrationCard", "attrs": ["url": .string(github), "provider": "github"]],
            ["type": "paragraph", "content": [
                ["type": "text", "text": "see "],
                ["type": "integrationMention", "attrs": ["url": "https://linear.app/o/issue/A-1", "provider": "linear"], "marks": [["type": "bold"]]],
                ["type": "text", "text": " and "],
                ["type": "text", "text": "the issue", "marks": [["type": "link", "attrs": ["href": .string(github), "integrationProvider": "github"]]]],
            ]],
            ["type": "subpages", "attrs": ["sortBy": "title-asc"]],
            ["type": "subpages"],
            ["type": "subpages", "attrs": ["sortBy": "upside-down"]],
        ]]
        let doc = ContentDocument(json: json)
        guard case .tabs(let tabs) = doc.blocks[0].kind else { Issue.record("expected tabs"); return }
        #expect(tabs.map(\.label) == ["One", "", "Three"])
        #expect(tabs.map(\.id) == ["ta", "t0.1", "t0.2"])
        #expect(tabs.map { $0.blocks.first?.plainText } == ["first", "second", "third"])
        #expect(doc.blocks[1].kind == .integrationCard(IntegrationLink(url: github, provider: "github")))

        guard case .paragraph(let text) = doc.blocks[2].kind else { Issue.record("expected paragraph"); return }
        var bold = InlineStyle()
        bold.bold = true
        #expect(text.inlines[1] == .marked(.integrationMention(IntegrationLink(url: "https://linear.app/o/issue/A-1", provider: "linear")), bold))
        guard case .text(_, let style) = text.inlines[3] else { Issue.record("expected linked text"); return }
        #expect(style.link == Link(href: github))

        #expect(doc.blocks[3].kind == .subpages(sortBy: .titleAscending))
        #expect(doc.blocks[4].kind == .subpages(sortBy: .manual))
        #expect(doc.blocks[5].kind == .subpages(sortBy: .manual))
    }

    @Test func docmost098Content() {
        let sharePoint = "https://contoso.sharepoint.com/sites/team"
        let json: JSONValue = ["type": "doc", "content": [
            ["type": "paragraph", "content": [
                ["type": "text", "text": "due "],
                ["type": "date", "attrs": ["date": "2026-11-20"], "marks": [["type": "bold"]]],
                ["type": "templatePlaceholder", "attrs": ["hint": "Name the owner"]],
                ["type": "date"],
            ]],
            ["type": "microsoftFile", "attrs": ["items": [
                ["driveId": "d", "itemId": "i", "webUrl": .string("\(sharePoint)/Plan.docx"), "name": "Plan.docx"],
                // Not SharePoint, credentials, plain http: the web leaves these out.
                ["driveId": "d", "itemId": "j", "webUrl": "https://example.com/x.docx", "name": "x.docx"],
                ["driveId": "d", "itemId": "k", "webUrl": "https://me:pw@contoso.sharepoint.com/y", "name": "y"],
                ["driveId": "d", "itemId": "l", "webUrl": "http://contoso.sharepoint.com/z", "name": "z"],
            ]]],
            ["type": "microsoftFolder", "attrs": ["driveId": "d", "itemId": "f", "webUrl": .string("\(sharePoint)/Shared"), "name": ""]],
            ["type": "microsoftFolder", "attrs": ["webUrl": "https://evil.sharepoint.com.example.org/", "name": "Evil"]],
            ["type": "audio", "attrs": ["src": "/api/files/a/memo.m4a", "name": "memo.m4a"]],
        ]]
        let doc = ContentDocument(json: json)
        guard case .paragraph(let text) = doc.blocks[0].kind else { Issue.record("expected paragraph"); return }
        var bold = InlineStyle()
        bold.bold = true
        #expect(text.inlines[1] == .marked(.date("2026-11-20"), bold))
        #expect(text.inlines[2] == .templatePlaceholder(hint: "Name the owner"))
        #expect(text.inlines[3] == .date(nil))
        guard case .cloudFiles(let files, .microsoft) = doc.blocks[1].kind else { Issue.record("expected files"); return }
        #expect(files.map(\.name) == ["Plan.docx"])
        #expect(files.first?.webURL?.absoluteString == "\(sharePoint)/Plan.docx")
        guard case .cloudFolder(let folder) = doc.blocks[2].kind else { Issue.record("expected folder"); return }
        #expect(folder.title == "\(sharePoint)/Shared")
        guard case .cloudFolder(let evil) = doc.blocks[3].kind else { Issue.record("expected folder"); return }
        #expect(evil.webURL == nil)
        guard case .media(let audio) = doc.blocks[4].kind else { Issue.record("expected audio"); return }
        #expect(audio.name == "memo.m4a")
    }

    /// Docmost 0.99's files and folders keep only addresses at their service, as on the web; a service the app doesn't know
    /// shows as an unknown block. An HTML block is a card, as its HTML isn't in the page.
    @Test func docmost099Content() {
        let json: JSONValue = ["type": "doc", "content": [
            ["type": "cloudFile", "attrs": ["provider": "box", "items": [
                ["itemId": "1", "webUrl": "https://acme.app.box.com/file/1", "name": "Plan.docx"],
                ["itemId": "2", "webUrl": "https://box.com.example.org/file/2", "name": "evil"],
                ["itemId": "3", "webUrl": "https://acme.app.box.com:8443/file/3", "name": "port"],
                ["itemId": "4", "webUrl": "https://www.dropbox.com/file/4", "name": "other service"],
            ]]],
            ["type": "cloudFolder", "attrs": ["provider": "dropbox", "webUrl": "https://www.dropbox.com/home/Team", "name": "Team", "view": "gallery"]],
            ["type": "cloudFolder", "attrs": ["provider": "dropbox", "webUrl": "https://evil.dropbox.com/x", "name": "Evil"]],
            ["type": "cloudFolder", "attrs": ["provider": "someday", "webUrl": "https://example.com/x", "name": "New"]],
            ["type": "htmlBlock", "attrs": ["htmlBlockId": "h1", "revision": 2]],
        ]]
        let blocks = ContentDocument(json: json).blocks
        guard case .cloudFiles(let files, .box) = blocks[0].kind else { Issue.record("expected Box files"); return }
        #expect(files.map(\.name) == ["Plan.docx"])
        guard case .cloudFolder(let folder) = blocks[1].kind else { Issue.record("expected folder"); return }
        #expect(folder.service == .dropbox && folder.webURL?.absoluteString == "https://www.dropbox.com/home/Team")
        guard case .cloudFolder(let evil) = blocks[2].kind else { Issue.record("expected folder"); return }
        #expect(evil.webURL == nil)
        #expect(blocks[3].kind == .unknown(type: "cloudFolder", []))
        #expect(blocks[4].kind == .htmlBlock)
    }

    /// Docmost 0.98.1's link previews show as links and cards (images and icons only from web addresses); an anchor
    /// shows nothing. The lists of pages keep their filters within what the server takes, subpages their heading, an
    /// image its link.
    @Test func docmost0981Content() {
        let page = "https://example.com/post"
        let json: JSONValue = ["type": "doc", "content": [
            ["type": "paragraph", "content": [
                ["type": "text", "text": "read "],
                ["type": "linkMention", "attrs": ["url": .string(page), "title": "A post"], "marks": [["type": "bold"]]],
                ["type": "sectionAnchor", "attrs": ["id": "here"]],
                ["type": "linkMention", "attrs": ["url": .string(page), "title": ""]],
                ["type": "linkMention", "attrs": ["url": ""]],
            ]],
            ["type": "linkCard", "attrs": ["url": .string(page), "title": "A post", "description": "About it",
                                           "image": "https://example.com/a.png", "icon": "javascript:alert(1)"]],
            ["type": "recentlyUpdated", "attrs": ["scope": "spaces", "spaceIds": ["s1", 2], "limit": 999, "hideHeading": true]],
            ["type": "itemsByLabel", "attrs": ["labels": ["a", "b"], "match": "all", "sortBy": "updatedAt",
                                               "sortDirection": "desc", "limit": 0, "heading": "  Docs ", "showSpace": true]],
            ["type": "subpages", "attrs": ["heading": " Contents ", "hideHeading": true]],
            ["type": "image", "attrs": ["src": "/files/a.png", "href": "https://example.com"]],
        ]]
        let doc = ContentDocument(json: json)
        guard case .paragraph(let text) = doc.blocks[0].kind else { Issue.record("expected paragraph"); return }
        #expect(text.inlines.count == 3)
        guard case .text(let title, let style) = text.inlines[1] else { Issue.record("expected linked text"); return }
        #expect(title == "A post")
        #expect(style.bold)
        #expect(style.link == Link(href: page))
        guard case .text(let address, _) = text.inlines[2] else { Issue.record("expected linked text"); return }
        #expect(address == page)
        #expect(doc.blocks[1].kind == .linkCard(WebPagePreview(url: page, title: "A post", description: "About it",
                                                             image: URL(string: "https://example.com/a.png"), icon: nil)))
        #expect(doc.blocks[2].kind == .recentlyUpdated(RecentlyUpdatedQuery(limit: 200, scope: .spaces, spaceIds: ["s1"]),
                                                        hidesHeading: true))
        #expect(doc.blocks[3].kind == .pagesByLabel(PagesByLabelQuery(labels: ["a", "b"], match: .all, sortBy: .updatedAt,
                                                                       ascending: false, limit: 1, heading: "Docs", showsSpace: true)))
        #expect(doc.blocks[4].kind == .subpages(sortBy: .manual, heading: "Contents", hidesHeading: true))
        guard case .image(let image) = doc.blocks[5].kind else { Issue.record("expected an image"); return }
        #expect(image.href == "https://example.com")
    }

    @Test func linkPreviewLocation() {
        #expect(WebPagePreview(url: "https://example.com/a%20b/").location == "example.com/a b")
        #expect(WebPagePreview(url: "https://example.com").location == "example.com")
        #expect(WebPagePreview(url: "not a url").location == "not a url")
    }

    @Test func calendarDays() {
        #expect(CalendarDay("2026-11-20")?.value == "2026-11-20")
        for invalid in ["2026-02-30", "2026-11-20T10:00:00Z", "20.11.2026", "2026-1-2", "", "0000-01-01"] {
            #expect(CalendarDay(invalid) == nil, "\(invalid)")
        }
        #expect(CalendarDay(nil) == nil)
        #expect(CalendarDay("2026-11-20")?.label(locale: Locale(identifier: "en_US")) == "Nov 20, 2026")
        // The day the calendar shows where the user is, not in UTC.
        let lateEvening = Date(timeIntervalSince1970: 1_795_726_800) // 2026-11-26 21:00 UTC
        #expect(CalendarDay(containing: lateEvening, in: TimeZone(identifier: "Europe/Berlin")!).value == "2026-11-26")
        #expect(CalendarDay(containing: lateEvening, in: TimeZone(identifier: "Asia/Tokyo")!).value == "2026-11-27")
    }

    /// Every day of a common year, of leap years and of a century that is none reads as its midnight UTC and stores as
    /// it came; a day the year lacks, a month or day out of range, or another character among the ten is no day.
    @Test func calendarDaysAreOnlyDaysTheYearHas() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        var misread: [String] = []
        for year in [2000, 2024, 2026, 2100] {
            let first = try #require(utc.date(from: DateComponents(year: year, month: 1, day: 1)))
            for offset in 0..<(utc.range(of: .day, in: .year, for: first)?.count ?? 0) {
                let date = try #require(utc.date(byAdding: .day, value: offset, to: first))
                let parts = utc.dateComponents([.year, .month, .day], from: date)
                let text = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
                if CalendarDay(text)?.date != date || CalendarDay(text)?.value != text { misread.append(text) }
            }
        }
        #expect(misread.isEmpty, "\(misread)")
        #expect(CalendarDay("2026-11-20")?.date == Date(timeIntervalSince1970: 1_795_132_800))
        for valid in ["2000-02-29", "2024-02-29", "0001-01-01", "9999-12-31"] {
            #expect(CalendarDay(valid)?.value == valid, "\(valid)")
        }
        for invalid in [
            "2026-02-29", "2100-02-29", "2026-04-31", "2026-11-31", "2026-13-01", "2026-00-10", "2026-11-00", "2026-11-32",
            "2026-11-2a", "+026-11-20", " 026-11-20", "2026/11/20", "2026-11-20 ", "2026-1-120", "20261120--", "2026--11-2",
            "２０２６-11-20", "2026-١١-20",
        ] {
            #expect(CalendarDay(invalid) == nil, "\(invalid)")
        }
    }

    @Test func emptyAndStringContent() {
        #expect(ContentDocument(json: nil).isEmpty)
        #expect(ContentDocument(json: .string("# markdown")).isEmpty)
        #expect(ContentDocument(json: ["type": "doc"]).isEmpty)
    }

    @Test func parsesLargeDocumentQuickly() throws {
        var blocks: [JSONValue] = []
        for index in 0..<1000 {
            blocks.append(["type": "paragraph", "content": [["type": "text", "text": .string("Paragraph \(index) with ")], ["type": "text", "text": "bold", "marks": [["type": "bold"]]]]])
        }
        let json: JSONValue = ["type": "doc", "content": .array(blocks)]
        let started = ContinuousClock.now
        let doc = ContentDocument(json: json)
        let elapsed = started.duration(to: .now)
        #expect(doc.blocks.count == 1000)
        #expect(elapsed < .milliseconds(500))
    }
}
