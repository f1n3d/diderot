import SwiftUI
import Testing
import UniformTypeIdentifiers
import WebKit
import DocmostKit
@testable import Diderot

/// Editor logic against a fake engine; the web engine's roundtrips are too fast and uneven for UI tests to hit.
struct DocumentModelTests {
    /// A character typed while the debounced save is out is still written on leaving the page or Undo (both flush).
    @Test(.timeLimit(.minutes(1))) func inputTypedDuringASaveIsFlushed() async throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Hello")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        engine.holdsNextSave = true
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)

        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeText.append(AttributedString("?"))
        model.activeTextChanged()
        engine.heldSave?.resume()
        while engine.heldSave != nil { try await Task.sleep(for: .milliseconds(10)) }
        await model.flush()

        #expect(engine.saved.map(\.plainText) == ["Hello!", "Hello!?"])
    }

    /// A connect that holds the page's changes waits on the model until its page takes it, once. The model keeps no
    /// callback of the page: a closure set by the page kept the page's state, and with it the model, alive after the page
    /// was gone.
    @Test func aHeldConnectWaitsOnTheModelUntilThePageTakesIt() throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        #expect(model.takeHeldChanges() == nil)

        let hold = EngineHold(open: 1, connect: 2)
        engine.onHeld?(hold)
        #expect(model.heldChanges == hold)
        #expect(model.takeHeldChanges() == hold)
        #expect(model.takeHeldChanges() == nil)
    }

    /// "Get started with" fills only a blank page (one empty line, as the web's `editor.isEmpty`): a template's blocks
    /// replace that line; on a page someone typed into meanwhile nothing changes.
    @Test func templateFillsOnlyABlankPage() async throws {
        let template = [PMNode(type: "heading", attrs: ["level": 2], content: [PMNode(type: "text", text: "Agenda")]),
                        PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Punkt")])]
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        #expect(model.isBlank)
        #expect(await model.fill(with: template))
        #expect(engine.replaced == [.path([0], type: "paragraph")])
        #expect(engine.replacedWith == [template])

        engine.document = PMNode(type: "doc", content: [PMNode(type: "paragraph", content: [PMNode(type: "text", text: "x")])])
        engine.sendDocument()
        #expect(!model.isBlank)
        #expect(await model.fill(with: template) == false)
        #expect(engine.replacedWith.count == 1)
    }

    /// An empty text block shows the web's placeholder (German, as the app's tests run): the hint at "/" in a paragraph,
    /// the short one in a paragraph of a column, table cell, callout, quote or footnote, the level in a heading, none in
    /// a code block.
    @Test func emptyBlocksShowTheWebsPlaceholders() throws {
        func shown(_ type: String, level: Int = 1, in parent: String?) -> String? {
            DocumentModel.placeholder(type: type, level: level, parentType: parent).map { String(localized: $0) }
        }
        #expect(shown("paragraph", in: "doc") == "Schreib etwas. Gib „/“ für Befehle ein")
        #expect(shown("paragraph", in: "listItem") == "Schreib etwas. Gib „/“ für Befehle ein")
        for parent in ["column", "tableCell", "tableHeader", "callout", "blockquote", "footnote"] {
            #expect(shown("paragraph", in: parent) == "Schreiben …", "in \(parent)")
        }
        #expect(shown("heading", level: 2, in: "doc") == "Überschrift 2")
        #expect(shown("detailsSummary", in: "details") == "Titel")
        #expect(shown("codeBlock", in: "doc") == nil)

        // The active block's: a paragraph in a callout.
        let paragraph = PMNode(type: "paragraph")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "callout", content: [paragraph])]))
        let model = try Self.model(engine)
        #expect(model.activePlaceholder == nil)
        model.activate(NodeRef(path: [0, 0], node: paragraph), node: paragraph)
        #expect(model.activePlaceholder.map { String(localized: $0) } == "Schreiben …")
    }

    /// A callout's emoji from the emoji keyboard, as the web's callout menu sets it: an emoji picked becomes its icon, the
    /// keyboard's delete key takes the icon away, and closing the keyboard changes nothing. The callout's line stays the
    /// one being edited meanwhile.
    @Test func calloutIconFromTheEmojiKeyboard() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p"], content: [PMNode(type: "text", text: "Hinweis")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "callout", content: [paragraph])]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0], node: paragraph), node: paragraph)

        // Without an icon, the delete key has nothing to take away.
        model.pickCalloutIcon(path: [0])
        model.finishEmoji(.removed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.attributeValues.isEmpty, "a missing icon was taken away")

        model.pickCalloutIcon(path: [0])
        #expect(model.editsEmoji)
        model.pickCalloutIcon(path: [9])  // A second tap while the keyboard is open changes nothing.
        model.finishEmoji(.picked("🎉"))
        await until { !engine.attributeValues.isEmpty }
        #expect(engine.attributeValues == [["icon": .string("🎉")]])
        #expect(engine.attributeTargets.last == .path([0], type: "callout"), "not the callout, or without its type")
        #expect(model.active?.ref.path == [0, 0])
        #expect(String(model.activeText.characters) == "Hinweis", "the emoji went into the text")

        engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "callout", attrs: ["icon": "🎉"], content: [paragraph])]))
        await until { model.node(at: [0])?.string("icon") != nil }
        model.pickCalloutIcon(path: [0])
        model.finishEmoji(.removed)
        await until { engine.attributeValues.count >= 2 }
        #expect(engine.attributeValues.last == ["icon": .null])

        model.pickCalloutIcon(path: [0])
        model.finishEmoji(.dismissed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.attributeValues.count == 2, "closing the keyboard changed the icon")
        #expect(!model.editsEmoji)

        // Editing ends with the keyboard open (a collaborator deletes the callout): the pick would go to the callout that
        // is at that place then.
        model.pickCalloutIcon(path: [0])
        model.deactivate()
        #expect(!model.editsEmoji, "the emoji keyboard outlived the editing")
        model.finishEmoji(.picked("🎉"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.attributeValues.count == 2, "an emoji went to a callout nobody edits")
    }

    /// Paragraphs and headings align and indent as on the web (TipTap's TextAlign, Docmost's Indent): the toolbar sets
    /// the block's attributes, indentation in steps from 0 to 8. A list item aligns but its buttons move the item, so
    /// it doesn't indent; a table cell neither aligns (the table's row does) nor indents.
    @Test func paragraphsAlignAndIndentAsOnTheWeb() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p", "indent": 7], content: [PMNode(type: "text", text: "Hallo")])
        let itemLine = PMNode(type: "paragraph", attrs: ["id": "i"], content: [PMNode(type: "text", text: "Punkt")])
        let cellLine = PMNode(type: "paragraph", attrs: ["id": "c"], content: [PMNode(type: "text", text: "Zelle")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            paragraph,
            PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [itemLine])]),
            PMNode(type: "table", content: [PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: [cellLine])])]),
        ]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        #expect(model.alignsActiveBlock)
        #expect(model.activeAlignment == .left)

        await model.alignActive(.center)
        #expect(engine.attributeValues.last == ["textAlign": .string("center")])
        #expect(model.activeAlignment == .center)
        #expect(model.activeIndentSteps?.indent == true)
        await model.indentActive(inward: true)
        #expect(engine.attributeValues.last == ["indent": .number(8)])
        #expect(model.activeIndentSteps?.indent == false)
        await model.indentActive(inward: true)
        #expect(engine.attributeValues.count == 2, "indented beyond 8 steps")
        await model.indentActive(inward: false)
        #expect(engine.attributeValues.last == ["indent": .number(7)])

        model.activate(NodeRef(path: [1, 0, 0], node: itemLine), node: itemLine)
        #expect(model.alignsActiveBlock)
        #expect(model.activeIndentSteps == nil)
        model.activate(NodeRef(path: [2, 0, 0, 0], node: cellLine), node: cellLine)
        #expect(!model.alignsActiveBlock)
        #expect(model.activeIndentSteps == nil)
    }

    /// Headings align and indent like paragraphs; a justified one reads as justified, which the toolbar doesn't offer.
    /// Indentation steps from where the block shows (0 to 8), also where another client stored more or less. A list in
    /// a table cell is in the table: neither aligns nor indents.
    @Test func headingsAndOddValuesAlignAndIndentAsShown() async throws {
        func heading(_ id: String, _ extra: [String: JSONValue]) -> PMNode {
            var attrs: [String: JSONValue] = ["id": .string(id), "level": 2]
            attrs.merge(extra) { $1 }
            return PMNode(type: "heading", attrs: attrs, content: [PMNode(type: "text", text: id)])
        }
        let justified = heading("j", ["textAlign": "justify"]), deep = heading("d", ["indent": 10]), below = heading("b", ["indent": -2])
        let cellItem = PMNode(type: "paragraph", attrs: ["id": "c"], content: [PMNode(type: "text", text: "Zelle")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            justified, deep, below,
            PMNode(type: "table", content: [PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: [
                PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [cellItem])]),
            ])])]),
        ]))
        let model = try Self.model(engine)

        model.activate(NodeRef(path: [0], node: justified), node: justified)
        #expect(model.alignsActiveBlock)
        #expect(model.activeAlignment == .justify)
        await model.alignActive(.right)
        #expect(engine.attributeValues.last == ["textAlign": .string("right")])

        model.activate(NodeRef(path: [1], node: deep), node: deep)
        #expect(model.activeIndentSteps?.indent == false)
        await model.indentActive(inward: false)
        #expect(engine.attributeValues.last == ["indent": .number(7)])

        model.activate(NodeRef(path: [2], node: below), node: below)
        #expect(model.activeIndentSteps?.outdent == false)
        await model.indentActive(inward: true)
        #expect(engine.attributeValues.last == ["indent": .number(1)])

        model.activate(NodeRef(path: [3, 0, 0, 0, 0, 0], node: cellItem), node: cellItem)
        #expect(!model.alignsActiveBlock)
        #expect(model.activeIndentSteps == nil)
    }

    /// Switching the list type with input pending: the input goes first, as typing sends it (with its base, so a
    /// collaborator's edit of the item stays), and the engine switches the list it has then (Engine/tools/
    /// conversions-check.ts). Nothing stays pending (it would hide a collaborator's later edit and overwrite it on leaving),
    /// and the item reopens with the text despite older events.
    @Test(.timeLimit(.minutes(1))) func listTypeSwitchSendsPendingInputFirst() async throws {
        func list(_ type: String, _ text: String) -> PMNode {
            PMNode(type: type, content: [PMNode(type: "listItem", content: [
                PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)]),
            ])])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [list("bulletList", "Eins")]))
        let model = try Self.model(engine)
        let item = try #require(model.node(at: [0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0], node: item), node: item)

        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        engine.convertResult = .moved(EngineCursor(path: [0, 0, 0], offset: 5))
        engine.whileInserting = {
            engine.sendDocument()  // an event from before the change
            engine.document = PMNode(type: "doc", content: [list(engine.converted.isEmpty ? "bulletList" : "orderedList", "Eins!")])
        }
        model.convertActive(to: .orderedList)
        while engine.converted.isEmpty || model.active == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.map(\.plainText) == ["Eins!"])
        #expect(engine.bases.first??.plainText == "Eins")
        #expect(engine.converted.first?.target == .id("a") && engine.converted.first?.kind == "orderedList")
        #expect(model.active?.ref.path == [0, 0, 0])
        #expect(String(model.activeText.characters) == "Eins!")

        engine.whileInserting = nil
        engine.document = PMNode(type: "doc", content: [list("orderedList", "Eins! Zwei")])  // a collaborator's edit
        engine.sendDocument()
        await model.flush()  // leaving the page

        #expect(model.node(at: [0, 0, 0])?.plainText == "Eins! Zwei")
        #expect(engine.saved.count == 1)
    }

    /// Return mid-title in a toggle, its cursor right after the break as the text view leaves it, is one Return: the title
    /// stays whole on screen, and the engine gets the text on both sides of the cursor, which it keeps together
    /// (Engine/tools/keys-check.ts); the cursor goes to the line it adds.
    @Test(.timeLimit(.minutes(1))) func returnInToggleTitleKeepsTitleWhole() async throws {
        let title = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "TiTel")])
        let line = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Inhalt")])
        func toggle(_ lines: [PMNode]) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "details", attrs: ["open": .bool(true)], content: [title, PMNode(type: "detailsContent", content: lines)])])
        }
        let engine = FakeDocumentEngine(document: toggle([line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0], node: title), node: title)
        engine.enterResult = .moved(EngineCursor(path: [0, 1, 0], offset: 0))
        var shown: String?
        engine.whileInserting = {
            shown = String(model.activeText.characters)  // while the engine has the key
            engine.document = toggle([PMNode(type: "paragraph", attrs: ["id": "n"]), line])
        }

        let text = model.activeText.characters
        model.activeText.insert(AttributedString("\n"), at: text.index(text.startIndex, offsetBy: 2))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 3))
        model.activeTextChanged()
        while model.active?.ref.id != "n" { try await Task.sleep(for: .milliseconds(10)) }

        #expect(shown == "TiTel")
        #expect(engine.enteredLines.isEmpty)
        let enter = try #require(engine.enters.first)
        #expect(enter.node.plainText == "Ti" && enter.after.map(\.plainText) == ["Tel"])
    }

    /// Text pasted with line breaks goes in one step of the engine, each line where Return puts it (Engine/tools/
    /// keys-check.ts), and the cursor goes where the paste ends: one Return per line took seconds for 100 lines, the
    /// editor jumping from line to line, and left the cursor at the last line's start. Windows (CR LF), old Mac (CR) and
    /// Unicode paragraph (U+2029) line ends split as "\n" does: in Swift each of them is a Character that isn't "\n", so
    /// the lines stayed one paragraph, the CR saved in its text. A hard break (U+2028) stays in its line.
    @Test(.timeLimit(.minutes(1))) func pastedLinesGoInOneStepAtEveryLineEnd() async throws {
        func line(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("a", "xyz")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("a", "xyz")), node: line("a", "xyz"))
        engine.enterResult = .moved(EngineCursor(path: [4], offset: 0))
        engine.whileInserting = {
            engine.document = PMNode(type: "doc", content: [line("a", "xyA"), line("b", "B"), line("c", "Cc"), line("d", "D"), line("e", "Ez")])
        }

        // Pasted after "xy", the cursor after the paste (11 characters: CR LF is one), as the text view leaves them.
        let text = model.activeText.characters
        model.activeText.insert(AttributedString("A\nB\r\nC\u{2028}c\rD\u{2029}E"), at: text.index(text.startIndex, offsetBy: 2))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 13))
        model.activeTextChanged()
        while model.active?.ref.id != "e" { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.enters.isEmpty)
        let paste = try #require(engine.enteredLines.first)
        #expect(engine.enteredLines.count == 1)
        #expect(paste.node.plainText == "xyA")
        #expect(paste.lines.map { $0.map(\.plainText).joined() } == ["B", "Cc", "D", "Ez"])
        #expect(paste.lines.dropFirst().first?.map(\.type) == ["text", "hardBreak", "text"])
        #expect(model.cursorRequest == .offset(1))
    }

    /// Only the line ends of paragraphs end a line: Word's break within a paragraph (U+000B), a form feed and NEL don't,
    /// though Swift counts them as newlines too.
    @Test func onlyParagraphLineEndsEndALine() {
        #expect(["\n", "\r", "\r\n", "\u{2029}"].allSatisfy(DocumentModel.isLineEnd))
        #expect(!["\u{2028}", "\u{000B}", "\u{000C}", "\u{0085}", "a"].contains(where: DocumentModel.isLineEnd))
    }

    /// Two pasted lines are one Return, and the cursor goes where the paste ends too, not to the new line's start.
    @Test(.timeLimit(.minutes(1))) func twoPastedLinesPutTheCursorAtTheirEnd() async throws {
        func line(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("a", "xyz")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("a", "xyz")), node: line("a", "xyz"))
        engine.enterResult = .moved(EngineCursor(path: [1], offset: 0))
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [line("a", "xyA"), line("b", "Bz")]) }

        let text = model.activeText.characters
        model.activeText.insert(AttributedString("A\nB"), at: text.index(text.startIndex, offsetBy: 2))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 5))
        model.activeTextChanged()
        while model.active?.ref.id != "b" { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.enteredLines.isEmpty)
        #expect(engine.enters.first?.node.plainText == "xyA" && engine.enters.first?.after.map(\.plainText) == ["Bz"])
        #expect(model.cursorRequest == .offset(1))
    }

    /// A toggle's title stays whole as on Return there: pasted lines keep what was after the cursor in the title and go
    /// into its content, also two lines (the paste proxy hands plain text to `pasteLink`), at any line end. Pasted by the
    /// text view, they all ran together in the title. Also where the paste's first character joins the one before the
    /// cursor (an accent, a skin tone): counted apart, the two parts had one character more than the title, and the cut
    /// ran past the last line's end and ended the app.
    @Test(.timeLimit(.minutes(1)), arguments: [
        ("TiTel", 2, "A\r\nB", "TiATel", "B"),
        ("TiTel", 2, "A\u{2029}B", "TiATel", "B"),
        ("Cafe", 4, "\u{0301}\nNext", "Café", "Next"),
        ("CafeX", 4, "\u{0301}\nN", "CaféX", "N"),
        ("👍", 1, "🏽\nmehr", "👍🏽", "mehr"),
    ]) func pastedLinesKeepAToggleTitleWhole(title: String, cursor: Int, pasted: String, kept: String, line: String) async throws {
        let summary = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: title)])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "details", attrs: ["open": .bool(true)], content: [summary, PMNode(type: "detailsContent", content: [PMNode(type: "paragraph")])]),
        ]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0], node: summary), node: summary)
        engine.enterResult = .moved(EngineCursor(path: [0, 1, 0], offset: 0))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: cursor))

        #expect(model.pasteLink(pasted))
        while engine.enteredLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.enters.isEmpty)
        let paste = try #require(engine.enteredLines.first)
        #expect(paste.node.plainText == kept)
        #expect(paste.lines.map { $0.map(\.plainText).joined() } == [line])
    }

    /// Lines dictated into a toggle's title (no paste to say where the cursor was) don't cut the title at a cursor the text
    /// view may not have moved yet: the title keeps the first line, the others go into its content.
    @Test(.timeLimit(.minutes(1))) func dictatedLinesDontCutATitle() async throws {
        let title = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "TiTel")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "details", attrs: ["open": .bool(true)], content: [title, PMNode(type: "detailsContent", content: [PMNode(type: "paragraph")])]),
        ]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0], node: title), node: title)
        engine.enterResult = .moved(EngineCursor(path: [0, 1, 0], offset: 0))

        let text = model.activeText.characters
        model.activeText.insert(AttributedString("A\nB\nC"), at: text.index(text.startIndex, offsetBy: 2))
        model.activeTextChanged()
        while engine.enteredLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        let lines = try #require(engine.enteredLines.first)
        #expect(lines.node.plainText == "TiA")
        #expect(lines.lines.map { $0.map(\.plainText).joined() } == ["B", "CTel"])
    }

    /// A toggle without `open` is closed, as on the web: Backspace in the empty line after it, which the engine removes,
    /// goes to its title, not into its hidden content.
    @Test(.timeLimit(.minutes(1))) func toggleWithoutOpenIsClosed() async throws {
        let title = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "Titel")])
        let content = PMNode(type: "detailsContent", content: [PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Inhalt")])])
        let line = PMNode(type: "paragraph")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "details", content: [title, content]), line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [1], node: line), node: line)
        engine.backspaceResult = .done(.remove, cursor: nil)

        #expect(model.backspaceAtStart())
        while model.active?.ref.path == [1] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.active?.ref.path == [0, 0])
    }

    /// Typing right before Return: the save's document event can arrive while Return is in flight; the cursor still goes
    /// into the new paragraph, not the block after it.
    @Test(.timeLimit(.minutes(1))) func returnRightAfterTypingFocusesNewParagraph() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", "Zwei")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let first = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: first), node: first)
        engine.whileInserting = {
            // The commit's document event is handled first; then the engine holds the new paragraph.
            engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins!"), paragraph("b", "Zwei")])
            engine.sendDocument()
            engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins!"), paragraph("c", nil), paragraph("b", "Zwei")])
        }

        model.activeText.append(AttributedString("!\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.sendDocument()  // Return's own document event

        #expect(engine.enters.map(\.node.plainText) == ["Eins!"])
        #expect(model.active?.ref == NodeRef(path: [1], id: "c"))
    }

    /// Return at a line's start: the empty line the editor keeps goes with the key, not in a save of its own. The editor
    /// reports that change while Return is out; taken as input, it was saved 400 ms later by the line's id, which UniqueID
    /// gives the block with the text (as on the web), and emptied it.
    @Test(.timeLimit(.minutes(1))) func returnAtLineStartDoesNotEmptyTheText() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins")]))
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock
        let line = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: line), node: line)
        engine.whileInserting = {
            // The editor reports the kept (empty) line while the engine works, as SwiftUI's `onChange` does.
            model.activeTextChanged()
            engine.document = PMNode(type: "doc", content: [paragraph("b", nil), paragraph("a", "Eins")])
        }

        model.activeText.insert(AttributedString("\n"), at: model.activeText.startIndex)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(after: model.activeText.startIndex))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.sendDocument()
        await clock.advance(by: .milliseconds(400))

        #expect(engine.enters.map(\.node.plainText) == [""])
        #expect(engine.saved.isEmpty)
    }

    /// "/" and the toolbar offer what the engine says the line can turn into, in the menus' order: none for a toggle's
    /// title or a footnote's text, a heading for an item's only line (Engine/tools/conversions-check.ts has the rules).
    /// Until the engine has answered, everything but in a toggle's title or a footnote's text, and it refuses what
    /// doesn't fit.
    @Test(.timeLimit(.minutes(1))) func conversionsAreTheEngines() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "x")])
        let title = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "Titel")])
        let toggle = PMNode(type: "details", attrs: ["open": .bool(true)], content: [title, PMNode(type: "detailsContent", content: [PMNode(type: "paragraph")])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line, toggle]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [1, 0], node: title), node: title)
        #expect(model.conversionTemplates.isEmpty)
        model.activate(NodeRef(path: [0], node: line), node: line)
        #expect(model.conversionTemplates == [.paragraph, .heading1, .heading2, .heading3, .bulletList, .orderedList, .taskList, .quote, .callout, .toggle, .codeBlock])

        engine.conversionKinds = ["quote", "paragraph", "taskList", "syncedBlock"]
        engine.sendDocument()
        while model.answers?.conversions == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.conversionTemplates == [.paragraph, .taskList, .quote])

        engine.conversionKinds = []
        engine.sendDocument()
        while model.answers?.conversions != [] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.conversionTemplates.isEmpty)
    }

    /// The kind of the item's list already does nothing: editing goes on in the line, and the engine isn't asked.
    @Test func itsOwnListKindDoesNothing() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [line])]),
        ]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        model.convertActive(to: .bulletList)
        try await Task.sleep(for: .milliseconds(200))
        #expect(engine.converted.isEmpty)
        #expect(model.active?.ref.id == "a")
    }

    /// A pasted web link goes in as a link, as on the web (Tiptap's paste rule); over selected text it links that text;
    /// other text, other schemes and code blocks paste as usual.
    @Test func pastedLinkBecomesALink() throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Hallo Welt")])
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph, code]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let url = try #require(URL(string: "https://example.com/a"))

        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        #expect(model.pasteLink(" https://example.com/a\n"))
        #expect(String(model.activeText.characters) == "Hallo Welthttps://example.com/a")
        #expect(model.activeText.runs.contains { $0.link == url && String(model.activeText[$0.range].characters) == url.absoluteString })

        // Over "Welt": the word becomes the link.
        let start = model.activeText.characters.index(model.activeText.startIndex, offsetBy: 6)
        let end = model.activeText.characters.index(start, offsetBy: 4)
        model.activeSelection = AttributedTextSelection(range: start..<end)
        #expect(model.pasteLink(url.absoluteString))
        #expect(String(model.activeText.characters) == "Hallo Welthttps://example.com/a")
        #expect(model.activeText[start..<end].runs.allSatisfy { $0.link == url })
        #expect(Self.selected(model) == [6, 10], "the word stays selected")

        #expect(!model.pasteLink("two words"))
        #expect(!model.pasteLink("mailto:someone@example.com"))
        model.activate(NodeRef(path: [1], node: code), node: code)
        #expect(!model.pasteLink(url.absoluteString))
    }

    /// A mention shown as a card splits its paragraph there, as on the web: the text before (without its trailing
    /// space), the card, the text after. Whether the card fits there is the engine's to say, asked with those blocks in
    /// the paragraph's place, as the web asks its schema (not in place of a list item's first line, nor in a table
    /// cell); a heading is no paragraph to split.
    @Test func mentionAsCardSplitsItsParagraph() async throws {
        let url = "https://github.com/o/r/issues/1"
        let mention = PMNode(type: "integrationMention", attrs: ["url": .string(url), "provider": "github"])
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Siehe "), mention, PMNode(type: "text", text: " danach")])
        let item = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [PMNode(type: "paragraph", content: [mention])])])
        let cell = PMNode(type: "table", content: [PMNode(type: "tableRow", content: [
            PMNode(type: "tableCell", content: [PMNode(type: "paragraph", content: [PMNode(type: "text", text: "x "), mention])]),
        ])])
        let heading = PMNode(type: "heading", attrs: ["level": 2], content: [PMNode(type: "text", text: "x "), mention])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph, item, cell, heading]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        func target(_ path: [Int]) throws -> DocumentModel.MentionTarget {
            DocumentModel.MentionTarget(ref: NodeRef(path: path, node: try #require(model.node(at: path))), index: 0, url: url, provider: "github")
        }

        let refused: [BlockTarget] = [.path([1, 0, 0], type: "paragraph"), .path([2, 0, 0, 0], type: "paragraph")]
        engine.fitting = { place, _ in !refused.contains { $0 == place.target } }
        #expect(try await !model.canShowAsCard(target([1, 0, 0])))
        #expect(try await !model.canShowAsCard(target([2, 0, 0, 0])))
        #expect(try await !model.canShowAsCard(target([3])))
        #expect(engine.fitQuestions.count == 2)
        let first = try target([0])
        #expect(await model.canShowAsCard(first))
        let card = [
            PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Siehe")]),
            PMNode(type: "integrationCard", attrs: ["url": .string(url), "provider": "github"]),
            PMNode(type: "paragraph", content: [PMNode(type: "text", text: "danach")]),
        ]
        #expect(engine.fitQuestions.last?.place == BlockPlace(target: .path([0], type: "paragraph"), position: .replace))
        #expect(engine.fitQuestions.last?.candidates == [card])
        await model.showMention(first, as: .card)
        #expect(engine.replacedWith.last == [
            PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Siehe")]),
            PMNode(type: "integrationCard", attrs: ["url": .string(url), "provider": "github"]),
            PMNode(type: "paragraph", content: [PMNode(type: "text", text: "danach")]),
        ])
    }

    /// A mention shown as a card is made from its paragraph as the engine holds it, which a collaborator typed into while
    /// the page's copy lagged behind: their words stay. A mention that went in before it since isn't the one shown.
    @Test func mentionAsCardKeepsACollaboratorsWords() async throws {
        let url = "https://github.com/o/r/issues/1"
        let mention = PMNode(type: "integrationMention", attrs: ["url": .string(url), "provider": "github"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p1"], content: [PMNode(type: "text", text: "Siehe "), mention])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        let target = DocumentModel.MentionTarget(ref: NodeRef(path: [0], node: paragraph), index: 0, url: url, provider: "github")

        let typed = PMNode(type: "paragraph", attrs: ["id": "p1"], content: [PMNode(type: "text", text: "Siehe auch "), mention])
        engine.document = PMNode(type: "doc", content: [typed])
        await model.showMention(target, as: .card)
        #expect(engine.replacedWith.last == [
            PMNode(type: "paragraph", attrs: ["id": "p1"], content: [PMNode(type: "text", text: "Siehe auch")]),
            PMNode(type: "integrationCard", attrs: ["url": .string(url), "provider": "github"]),
        ])
        #expect(engine.expectations.last == typed)

        let other = PMNode(type: "integrationMention", attrs: ["url": "https://github.com/o/r/issues/2", "provider": "github"])
        engine.document = PMNode(type: "doc", content: [
            PMNode(type: "paragraph", attrs: ["id": "p1"], content: [other, PMNode(type: "text", text: " "), mention]),
        ])
        await model.showMention(target, as: .card)
        #expect(engine.replacedWith.count == 1)
        #expect(model.errorMessage != nil)
    }

    /// A status edited in its sheet goes into the paragraph as the engine holds it, a collaborator's words in it included,
    /// while the status at its index is the one the sheet opened with. Their status put before it meanwhile makes the
    /// edit refused: taken by its index alone, theirs was overwritten.
    @Test func atomEditKeepsACollaboratorsAtom() async throws {
        let mine = PMNode(type: "status", attrs: ["text": "Offen", "color": "gray"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p1"], content: [PMNode(type: "text", text: "Stand "), mine])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.editAtom(blockIdentity: "p1", type: "status", index: 0)
        guard let sheet = model.editorSheet, case .status(let target, _, _) = sheet else {
            Issue.record("No status sheet")
            return
        }
        #expect(model.takes(sheet))
        let done = PMNode(type: "status", attrs: ["text": "Fertig", "color": "green"])
        func page(_ inlines: PMNode...) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "p1"], content: inlines)])
        }

        engine.document = page(PMNode(type: "text", text: "Stand heute "), mine)
        await model.applyAtom(done, type: "status", target: target)
        #expect(engine.saved.last == page(PMNode(type: "text", text: "Stand heute "), done).children[0])
        #expect(model.errorMessage == nil)

        let theirs = PMNode(type: "status", attrs: ["text": "Blockiert", "color": "red"])
        engine.document = page(theirs, PMNode(type: "text", text: " Stand "), mine)
        await model.applyAtom(done, type: "status", target: target)
        #expect(engine.saved.count == 1)
        #expect(model.errorMessage != nil)
        engine.sendDocument()
        #expect(!model.takes(sheet), "the sheet stays open with what was typed")
    }

    /// A link shown as a card in the line being edited: the line's input goes in first, with its base, and the card's
    /// blocks take the line's place only while it is what they were made from. A collaborator's words in it since make
    /// the engine refuse them; written over the line unchecked, they were gone.
    @Test(.timeLimit(.minutes(1))) func cardInTheActiveLineKeepsACollaboratorsWords() async throws {
        let url = "https://github.com/o/r/issues/1"
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p1"], content: [
            PMNode(type: "text", text: "Siehe "), PMNode(type: "text", marks: [PMMark(type: "link", attrs: ["href": .string(url)])], text: url),
        ])
        func editing() async throws -> (FakeDocumentEngine, DocumentModel) {
            let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
            let model = try Self.model(engine)
            model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
            while model.answers == nil { try await Task.sleep(for: .milliseconds(10)) }
            return (engine, model)
        }
        func showCard(_ engine: FakeDocumentEngine, _ model: DocumentModel) async throws {
            let link = try #require(model.activeText.runs.first { $0.link != nil }?.range)
            model.showLink(in: link, provider: "github", as: .card)
            while engine.replacedWith.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        }

        // Nobody else in the line: the card goes in, against the line as the editor showed it.
        var (engine, model) = try await editing()
        try await showCard(engine, model)
        #expect(engine.replacedWith.last == [
            PMNode(type: "paragraph", attrs: ["id": "p1"], content: [PMNode(type: "text", text: "Siehe")]),
            PMNode(type: "integrationCard", attrs: ["url": .string(url), "provider": "github"]),
            PMNode(type: "paragraph"),
        ])
        #expect(engine.expectations.last == paragraph)

        // Typed on while a collaborator typed in the line: the input is saved, and the card refused.
        (engine, model) = try await editing()
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        engine.collaboratorEdit = {
            engine.document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "p1"], content: [
                PMNode(type: "text", text: "Siehe auch "), PMNode(type: "text", marks: [PMMark(type: "link", attrs: ["href": .string(url)])], text: url),
            ])])
        }
        try await showCard(engine, model)
        #expect(engine.saved.last?.plainText == "Siehe \(url)!")
        #expect(engine.expectations.last == engine.saved.last)
        #expect(model.errorMessage != nil)
    }

    /// A pasted link to a page of this server becomes a mention of it, with the anchor, as on the web; a query such as
    /// `?commentId=` doesn't count, and a page that can't be found stays a link.
    @Test(.timeLimit(.minutes(1))) func pastedPageLinkBecomesAMention() async throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Hallo ")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.dependencies.serverURL = URL(string: "https://wiki.example.com")
        model.dependencies.currentUserId = "u1"
        let target = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p2","slugId":"Ab12","title":"Ziel"}"#.utf8))
        model.dependencies.lookUpPage = { slugId in slugId == "Ab12" ? target : nil }
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        func inlines() -> [PMNode] { DocumentModel.inlines(from: model.activeText, base: .body) }

        #expect(model.pasteLink("https://wiki.example.com/s/demo/p/ziel-Ab12?commentId=c1#abschnitt"))
        while !inlines().contains(where: { $0.type == "mention" }) { try await Task.sleep(for: .milliseconds(10)) }
        let mention = try #require(inlines().first { $0.type == "mention" })
        #expect(mention.string("label") == "Ziel")
        #expect(mention.string("entityType") == "page")
        #expect(mention.string("entityId") == "p2")
        #expect(mention.string("slugId") == "Ab12")
        #expect(mention.string("anchorId") == "abschnitt")
        #expect(mention.string("creatorId") == "u1")

        let missing = "https://wiki.example.com/p/fehlt-Zz99"
        #expect(model.pasteLink(missing))
        while !model.activeText.runs.contains(where: { $0.link?.absoluteString == missing }) { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A page title starting with a combining mark merges with the character before its mention, so the text gets shorter
    /// than both parts: the cursor after the mention stays inside it (it trapped).
    @Test(.timeLimit(.minutes(1))) func mentionOfTitleWithCombiningMarkKeepsTheCursorInside() async throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "see ")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.dependencies.serverURL = URL(string: "https://wiki.example.com")
        let target = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p2","slugId":"Ab12","title":"́Spec"}"#.utf8))
        model.dependencies.lookUpPage = { _ in target }
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)

        #expect(model.pasteLink("https://wiki.example.com/p/spec-Ab12"))
        // By its text: the merged mark leaves no clean run for the mention to be read back from.
        while !String(model.activeText.characters).hasSuffix("Spec") { try await Task.sleep(for: .milliseconds(10)) }
        guard case .insertionPoint(let cursor) = model.activeSelection.indices(in: model.activeText) else {
            Issue.record("no insertion point")
            return
        }
        #expect(cursor == model.activeText.endIndex)
    }

    /// While the link sheet holds the text, a pasted page link stays a link: the sheet keeps its range in that text, which
    /// the shorter mention would end before.
    @Test(.timeLimit(.minutes(1))) func pastedPageLinkStaysALinkWhileTheLinkSheetIsOpen() async throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Hallo ")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.dependencies.serverURL = URL(string: "https://wiki.example.com")
        let target = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p2","slugId":"Ab12","title":"Ziel"}"#.utf8))
        var answer: CheckedContinuation<Page?, Never>?
        model.dependencies.lookUpPage = { _ in await withCheckedContinuation { answer = $0 } }
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)

        let url = "https://wiki.example.com/p/ziel-Ab12"
        #expect(model.pasteLink(url))
        while answer == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.editsLink = true
        answer?.resume(returning: target)
        await until { model.activeText.runs.contains { $0.link?.absoluteString == url } }

        #expect(model.activeText.runs.contains { $0.link?.absoluteString == url })
        #expect(!DocumentModel.inlines(from: model.activeText, base: .body).contains { $0.type == "mention" })
    }

    /// "/bild" → Image drops the query before the picker opens, as on the web: gone on cancel, replaced by the uploads.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func mediaCommandRemovesSlashQuery(uploads: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let paragraph = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        /// Waits for the `count`-th save, then delivers the engine's document event for it.
        func waitForSave(_ count: Int) async throws {
            while engine.saved.count < count { try await Task.sleep(for: .milliseconds(10)) }
            engine.document = PMNode(type: "doc", content: Array(engine.saved.suffix(1)))
            engine.sendDocument()
        }

        model.activeText.append(AttributedString("/bild"))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        try await waitForSave(1)  // typing's debounced save, before the command is picked
        model.perform(.image)
        try await waitForSave(2)
        if uploads {
            await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: model.takeMediaTarget())
            #expect(engine.replaced == [.id("a")])
        } else {
            model.cancelMedia()
        }
        #expect(engine.saved.map(\.plainText) == ["/bild", ""])
    }

    /// "File attachment" makes every upload an attachment card, even an image; Image embeds it.
    @Test(arguments: [false, true]) func uploadsFollowMediaCommand(attachment: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        model.performAtEnd(attachment ? .attachment : .image)
        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: model.takeMediaTarget())

        #expect(engine.inserted.map(\.node.type) == [attachment ? "attachment" : "image"])
    }

    /// A second media command during an upload keeps its own placement and kind; the first upload used to take them
    /// over and clear them.
    @Test func secondMediaCommandKeepsItsTarget() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        model.performAtEnd(.image)
        let first = model.takeMediaTarget()  // its picker closed, the upload runs
        model.performAtEnd(.attachment)
        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: first)

        #expect(engine.inserted.map(\.node.type) == ["image"])
        #expect(model.pendingMedia?.action == .attachment)
    }

    /// An upload that finishes while the user writes in another block leaves that block's editor open, with what was
    /// typed; the keyboard used to close mid-sentence. A paragraph is followed by its id where the image pushes it; a code
    /// block, which has none, stays put above the image.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func uploadLeavesTheBlockBeingWrittenOpen(code: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Oben")])
        let written = code
            ? PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
            : PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Ich schreibe")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: code ? [written, line] : [line, written]))
        let model = try Self.model(engine)
        // "+" → Image in the line; its picker closed, and the upload runs while the user writes in the other block.
        model.requestMedia(.images, placement: .afterTopLevel(NodeRef(path: code ? [1] : [0], node: line)))
        let target = model.takeMediaTarget()
        model.activate(NodeRef(path: code ? [0] : [1], node: written), node: written)
        if code {
            model.activeCode += "2"
            model.activeCodeChanged()
        } else {
            model.activeText.append(AttributedString(" weiter"))
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
            model.activeTextChanged()
        }
        let image = Attachment(id: "i", fileName: "i.png", mimeType: "image/png")
        let placed = image.contentNode(asAttachment: false)
        engine.whileInserting = {
            engine.sendDocument(PMNode(type: "doc", content: code ? [written, line, placed] : [line, placed, written]))
        }

        await model.insertUploads([image], to: target)

        #expect(engine.inserted.map(\.node.type) == ["image"])
        #expect(model.active?.ref == (code ? NodeRef(path: [0], node: written) : NodeRef(path: [2], id: "b")))
        #expect(code ? model.activeCode == "let x = 12" : String(model.activeText.characters) == "Ich schreibe weiter")
    }

    /// A picture pasted into a line goes below it, also when another line is edited by the time its data is there, and below
    /// the line's list where the line can't have one below it.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aPastedPictureStaysWithItsLine(fits: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hier")])
        let other = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Dort")])
        let list = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [line])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [list, other]))
        engine.fitting = { _, _ in fits }
        let model = try Self.model(engine)
        model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        model.dependencies.sendUpload = { Attachment(id: "i", fileName: $0.fileName, mimeType: $0.mimeType) }
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        let picture = NSItemProvider()
        picture.registerDataRepresentation(for: .png, visibility: .all) { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { completion(Data("png".utf8), nil) }
            return nil
        }

        model.pastePictures(Task { [Task { try await UploadFile.picture(picture) }] })
        model.activate(NodeRef(path: [1], node: other), node: other)
        await until { !engine.inserted.isEmpty }

        #expect(engine.inserted.map(\.node.type) == ["image"])
        #expect(engine.inserted.map(\.target) == [fits ? .id("a") : .path([0], type: "bulletList")])
        #expect(engine.inserted.map(\.position) == [.after])
    }

    /// A picture pasted into an empty list item goes below its line; it went below the whole list. So too where the page is
    /// left right after the paste: the upload didn't count yet, so the engine closed, and the picture was to take the place
    /// of the line no longer edited, which the item refuses.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aPictureGoesBelowAnEmptyListLine(leaves: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let list = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [line])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [list]))
        engine.fitting = { place, _ in place != BlockPlace(target: .id("a"), position: .replace) }
        let model = try Self.model(engine)
        model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        model.dependencies.sendUpload = { Attachment(id: "i", fileName: $0.fileName, mimeType: $0.mimeType) }
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        var isOpen = false
        engine.whileInserting = { isOpen = !engine.lifecycle.contains("close") }

        let picture = NSItemProvider(item: Data("png".utf8) as NSData, typeIdentifier: UTType.png.identifier)
        model.pastePictures(Task { [Task { try await UploadFile.picture(picture) }] })
        if leaves { model.leave() }
        await until { !engine.inserted.isEmpty || !engine.replaced.isEmpty }

        #expect(engine.inserted.map(\.target) == [.id("a")])
        #expect(engine.inserted.map(\.position) == [.after])
        #expect(isOpen)
    }

    /// A pasted picture that can't be read is told like a photo that wasn't uploaded, and the others go in.
    @Test(.timeLimit(.minutes(1))) func aPastedPictureThatCannotBeReadIsTold() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hier")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        var notices: [String] = []
        model.dependencies.postAppNotice = { notices.append($0) }
        model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        model.dependencies.sendUpload = { Attachment(id: "i", fileName: $0.fileName, mimeType: $0.mimeType) }
        model.activate(NodeRef(path: [0], node: line), node: line)
        let broken = NSItemProvider(), picture = NSItemProvider()
        broken.registerDataRepresentation(for: .png, visibility: .all) { $0(nil, CocoaError(.fileReadCorruptFile)); return nil }
        picture.registerDataRepresentation(for: .png, visibility: .all) { $0(Data("png".utf8), nil); return nil }

        model.pastePictures(Task { [Task { try await UploadFile.picture(broken) }, Task { try await UploadFile.picture(picture) }] })
        await until { !engine.inserted.isEmpty }

        #expect(notices.count == 1)
        #expect(engine.inserted.map(\.node.type) == ["image"])
    }

    /// An upload that finishes after the user went back into the empty line it was to take goes after the line instead:
    /// put in its place, it took the line's editor, and the keyboard closed.
    @Test(arguments: [false, true]) func uploadGoesAfterTheEmptyLineBeingWritten(fromSlash: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        let ref = NodeRef(path: [0], node: line)
        model.requestMedia(.images, placement: fromSlash ? .replaceOrAfter(ref) : .afterTopLevel(ref))
        let target = model.takeMediaTarget()  // its picker closed, the upload runs
        model.activate(ref, node: line)

        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: target)

        #expect(engine.replaced.isEmpty)
        #expect(engine.inserted.map(\.target) == [.id("a")])
        #expect(engine.inserted.map(\.position) == [.after])
        #expect(model.active?.ref == ref)
    }

    /// A code block below an upload's place still ends editing when the upload goes in: it has no id to be followed by,
    /// and its path names the image then. What was typed reaches the engine first; saved by that path after the image,
    /// it would be refused.
    @Test(.timeLimit(.minutes(1))) func uploadAboveTheCodeBeingWrittenEndsItsEditing() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Oben")])
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line, code]))
        let model = try Self.model(engine)
        model.requestMedia(.images, placement: .afterTopLevel(NodeRef(path: [0], node: line)))
        let target = model.takeMediaTarget()
        model.activate(NodeRef(path: [1], node: code), node: code)
        model.activeCode += "2"
        model.activeCodeChanged()
        var savedBeforeImage: [String]?
        engine.whileInserting = {
            if !engine.inserted.isEmpty, savedBeforeImage == nil { savedBeforeImage = engine.saved.map(\.plainText) }
        }

        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: target)

        #expect(model.active == nil)
        #expect(savedBeforeImage == ["let x = 12"])
    }

    /// A code block tapped while that save went, also below the upload's place, ends editing the same way, with what
    /// was typed there saved first. It stayed open: its path named the code block above it once the image went in, and
    /// its input went into that one.
    @Test(.timeLimit(.minutes(1))) func uploadEndsTheEditingOfCodeTappedWhileItSaved() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Oben")])
        let first = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let second = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let y = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line, first, second]))
        let model = try Self.model(engine)
        model.requestMedia(.images, placement: .afterTopLevel(NodeRef(path: [0], node: line)))
        let target = model.takeMediaTarget()
        model.activate(NodeRef(path: [1], node: first), node: first)
        model.activeCode += "2"
        model.activeCodeChanged()
        let image = Attachment(id: "i", fileName: "i.png", mimeType: "image/png")
        var savedBeforeImage: [String]?
        engine.whileInserting = {
            guard !engine.inserted.isEmpty, savedBeforeImage == nil else { return }
            savedBeforeImage = engine.saved.map(\.plainText)
            engine.sendDocument(PMNode(type: "doc", content: [line, image.contentNode(asAttachment: false), first, second]))
        }
        engine.holdsNextSave = true

        let upload = Task { await model.insertUploads([image], to: target) }
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activate(NodeRef(path: [2], node: second), node: second)
        model.activeCode += "2"
        model.activeCodeChanged()
        engine.heldSave?.resume()
        await upload.value

        #expect(model.active == nil)
        #expect(savedBeforeImage?.last == "let y = 12")
    }

    /// "+" → Image in a line, and a collaborator adds an empty line above while the upload runs: the images go after the
    /// line where it is by then, or after its list. They went by its old place, and took the empty line's.
    @Test(arguments: [false, true]) func uploadFollowsItsLineWhenABlockGoesInAbove(inList: Bool) async throws {
        let above = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Oben")])
        let line = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Hier")])
        let block = inList ? PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [line])]) : line
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [above, block]))
        let model = try Self.model(engine)
        model.requestMedia(.images, placement: .afterTopLevel(NodeRef(path: inList ? [1, 0, 0] : [1], node: line)))
        let target = model.takeMediaTarget()  // its picker closed, the upload runs
        engine.sendDocument(PMNode(type: "doc", content: [above, PMNode(type: "paragraph", attrs: ["id": "n"]), block]))

        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: target)

        #expect(engine.replaced.isEmpty)
        #expect(engine.inserted.map(\.target) == [inList ? .path([2], type: "bulletList") : .id("b")])
        #expect(engine.inserted.map(\.position) == [.after])
    }

    /// "+" → Math block in a line, and a collaborator adds an empty line above while the sheet is open: the formula goes
    /// after the line, not in place of the empty one, which took the line's old place.
    @Test(.timeLimit(.minutes(1))) func sheetBlockFollowsItsLineWhenABlockGoesInAbove() async throws {
        let above = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Oben")])
        let line = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Hier")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [above, line]))
        let model = try Self.model(engine)
        model.applyMathBlock("x^2", slot: .insert(.afterTopLevel(NodeRef(path: [1], node: line))))
        engine.sendDocument(PMNode(type: "doc", content: [above, PMNode(type: "paragraph", attrs: ["id": "n"]), line]))

        model.editorSheetDismissed()
        while engine.inserted.isEmpty && engine.replaced.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.replaced.isEmpty)
        #expect(engine.inserted.first?.node.type == "mathBlock")
        #expect(engine.inserted.first?.target == .id("b"))
    }

    /// A math block or embed from its sheet goes in only after the sheet has closed (switching editors while it slides
    /// away can leave a UIKit animation running), and only once: a later cancelled sheet adds nothing.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func sheetBlockWaitsForDismissal(embed: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let paragraph = try #require(model.node(at: [0]))
        let ref = NodeRef(path: [0], node: paragraph)
        model.activate(ref, node: paragraph)

        if embed {
            model.applyEmbed(provider: .youtube, link: "https://www.youtube.com/watch?v=x", slot: .insert(.replaceOrAfter(ref)))
        } else {
            model.applyMathBlock("x^2", slot: .insert(.replaceOrAfter(ref)))
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.replaced.isEmpty)
        model.editorSheetDismissed()
        while engine.replaced.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        model.editorSheetDismissed()  // a later sheet, cancelled
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.replaced == [.id("a")])
    }

    /// The engine ends while the sheet closes: the page says that the block didn't go in. It went nowhere without a word.
    @Test func sheetBlockWithoutAnEngineIsSaid() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hier")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.applyMathBlock("x^2", slot: .insert(.afterTopLevel(NodeRef(path: [0], node: line))))
        Self.end(engine)
        model.editorSheetDismissed()
        await until { model.errorMessage != nil }
        #expect(model.errorMessage != nil && engine.inserted.isEmpty)
    }

    /// The engine ends beneath a sheet over a line and is back: what the sheet writes goes in where the sheet was opened,
    /// beside the input that waited. The line was no longer edited, and the sheet wrote nowhere. Where a collaborator changed
    /// the line meanwhile, the sheet can't write over it; the input still goes in, for the engine to merge with theirs. Nor
    /// was the line edited again where the input was being saved as the engine ended, with or without reaching the server.
    @Test(.timeLimit(.minutes(1)), arguments: [("Hallo Welt", false), ("Hallo liebe Welt", false), ("Hallo Welt", true), ("Hallo Welt!", true)])
    func sheetWritesIntoItsLineOnceTheEngineIsBack(now: String, isSaving: Bool) async throws {
        func line(_ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("Hallo Welt")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("Hallo Welt")), node: line("Hallo Welt"))
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        let target = EditorSheet.AtomTarget.insert(offset: 5)
        model.editorSheet = .status(target, text: "", color: "gray")
        if isSaving {
            engine.holdsNextSave = true
            while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
            engine.savesUnavailable = true
            engine.heldSave?.resume()
        }

        Self.end(engine)
        let sheet = try #require(model.editorSheet)
        #expect(model.active == nil && !model.takes(sheet))
        let failed = isSaving ? 2 : 1
        await until { engine.saved.count == failed }  // no engine takes it
        await Self.reopen(engine, with: PMNode(type: "doc", content: [line(now)]))
        let isUnchanged = now != "Hallo liebe Welt"
        #expect(model.takes(sheet) == isUnchanged)
        await until { engine.saved.count == failed + 1 }
        #expect(engine.saved.last?.plainText == "Hallo Welt!")
        #expect(engine.bases.last == line(now == "Hallo Welt!" ? now : "Hallo Welt"), "the input waiting, on the line it was typed into, but not twice")
        guard isUnchanged else {
            #expect(model.active == nil)
            return
        }
        #expect(String(model.activeText.characters) == "Hallo Welt!" && Self.selected(model) == [11])

        await model.applyAtom(PMNode(type: "status", attrs: ["text": "Offen", "color": "gray"]), type: "status", target: target)
        await until { engine.saved.last?.children.count == 3 }
        #expect(engine.saved.last?.children.map { $0.text ?? $0.type } == ["Hallo", "status", " Welt!"])
        #expect(engine.bases.last??.plainText == "Hallo Welt!")
    }

    /// The engine ends before it answers a save, with more typed meanwhile: what waits goes in over what the line holds by
    /// then, which the save can have reached. The letters there already went in a second time. The engine fills in a link's
    /// `rel`, so the line never equals the one sent.
    @Test(.timeLimit(.minutes(1)), arguments: [(" Welt", true), (" Welt!", true), (" Welt!?", true), (" Erde", false)])
    func inputGoesInOnceWhereASaveReachedTheServer(now: String, isOurs: Bool) async throws {
        func line(_ text: String, rel: JSONValue? = nil) -> PMNode {
            let link = PMMark(type: "link", attrs: ["href": "https://example.com"].merging(rel.map { ["rel": $0] } ?? [:]) { $1 })
            return PMNode(type: "paragraph", attrs: ["id": "a"], content: [
                PMNode(type: "text", marks: [link], text: "Hallo"), PMNode(type: "text", text: text),
            ])
        }
        let reached = line(now, rel: "nofollow")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line(" Welt")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line(" Welt")), node: line(" Welt"))
        engine.holdsNextSave = true
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeText.append(AttributedString("?"))
        model.activeTextChanged()

        Self.end(engine)
        engine.heldSave?.resume()
        await until { engine.saved.count == 2 && engine.heldSave == nil }
        await Self.reopen(engine, with: PMNode(type: "doc", content: [reached]))
        await until { engine.saved.count == 3 }
        #expect(engine.saved.last?.plainText == "Hallo Welt!?" && engine.bases.last == (isOurs ? reached : line(" Welt")))
    }

    /// Nothing is edited again where no sheet waits for the line, or where a line without an id isn't at its place any more:
    /// the keyboard would come up by itself, and another toggle's title would get this one's text, also with input waiting
    /// for the title.
    @Test(arguments: ["closed", "another", "there"]) func theLineComesBackOnlyForItsSheet(case now: String) async throws {
        func toggle(_ title: String) -> PMNode {
            PMNode(type: "details", content: [
                PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: title)]),
                PMNode(type: "detailsContent", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]),
            ])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [toggle("Eins")]))
        let model = try Self.model(engine)
        let title = toggle("Eins").children[0]
        model.activate(NodeRef(path: [0, 0], node: title), node: title)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        model.editsComment = true

        Self.end(engine)
        #expect(model.active == nil)
        if now == "closed" { model.editsComment = false }
        await Self.reopen(engine, with: PMNode(type: "doc", content: now == "another" ? [toggle("Neu"), toggle("Eins")] : [toggle("Eins")]))
        #expect(model.isEditable)
        #expect(model.active?.ref.path == (now == "there" ? [0, 0] : nil))
        if now == "there" { #expect(String(model.activeText.characters) == "Eins!") }
    }

    /// Floating "+" → heading at the page end: an older document event arrives mid-insert, with the empty last line
    /// still at the heading's path. The heading still gets the cursor.
    @Test func endInsertFocusesNewBlockDespiteOlderEvent() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        engine.whileInserting = {
            engine.sendDocument()  // an event from before the insert
            engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins"), PMNode(type: "heading", attrs: ["id": "c", "level": 2]), paragraph("b", nil)])
        }

        await model.insertTemplate(.heading2, placement: .end)
        engine.sendDocument()  // the insert's own document event

        #expect(model.active?.ref == NodeRef(path: [1], id: "c"))
    }

    /// Floating "+" at the page end while a collaborator types in the empty last line, their text in the engine, not in
    /// this copy: a heading goes before that line, a paragraph continues in it with their text; neither replaces it.
    @Test(arguments: [BlockTemplate.heading2, .paragraph]) func endInsertKeepsLastLine(template: BlockTemplate) async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", "Kollege")])

        await model.insertTemplate(template, placement: .end)

        #expect(engine.replaced.isEmpty)
        if template == .paragraph {
            #expect(engine.inserted.isEmpty)
            #expect(String(model.activeText.characters) == "Kollege")
        } else {
            let insert = try #require(engine.inserted.first)
            #expect(insert.target == .id("b") && insert.position == .before)
        }
    }

    /// Floating "+" at the page end after a collaborator removed the empty last line, which this copy still shows: a new
    /// paragraph goes in at the end and gets the cursor. Focusing nothing, the "+" did nothing.
    @Test func endInsertAfterTheLastLineWentAddsOne() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]))
        let model = try Self.model(engine)
        engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins")])
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("c", nil)]) }

        await model.insertTemplate(.paragraph, placement: .end)

        let insert = try #require(engine.inserted.first)
        #expect(insert.node.type == "paragraph" && insert.target == nil && insert.position == .after)
        #expect(model.active?.ref.id == "c")
    }

    /// "Text ▾" → synced block: an older document event arrives mid-wrap, with the block's text still where the wrapped
    /// block will be. The wrapped block still gets the cursor.
    @Test func syncedBlockWrapFocusesWrappedBlockDespiteOlderEvent() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        engine.whileInserting = {
            engine.sendDocument()  // an event from before the wrap
            engine.document = PMNode(type: "doc", content: [PMNode(type: "transclusionSource", content: [paragraph])])
        }

        engine.convertResult = .moved(EngineCursor(path: [0, 0], offset: 4))

        await model.wrapActiveInSyncedBlock()
        engine.sendDocument()  // the wrap's own document event

        #expect(engine.converted.first?.kind == "syncedBlock")
        #expect(model.active?.ref == NodeRef(path: [0, 0], id: "a"))
    }

    /// Return in an empty list item: an older document event arrives while the list makes way for the paragraph, with the
    /// list still at its path. The new paragraph still gets the cursor.
    @Test(.timeLimit(.minutes(1))) func listExitFocusesNewParagraphDespiteOlderEvent() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let list = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [paragraph("a", nil)])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [list, paragraph("b", "Zwei")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let item = try #require(model.node(at: [0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0], node: item), node: item)
        engine.enterResult = .moved(EngineCursor(path: [0], offset: 0))
        engine.whileInserting = {
            engine.sendDocument()  // an event from before Return
            engine.document = PMNode(type: "doc", content: [paragraph("c", nil), paragraph("b", "Zwei")])
        }

        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.sendDocument()  // Return's own document event

        #expect(model.active?.ref == NodeRef(path: [0], id: "c"))
    }

    /// Row below in a table: an older document event arrives while the engine adds the row, with the next row still at
    /// the new row's path. The new row still gets the cursor.
    @Test func tableRowFocusesNewRowDespiteOlderEvent() async throws {
        func table(_ rows: [(id: String, text: String?)]) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "table", content: rows.map { row in
                PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: [
                    PMNode(type: "paragraph", attrs: ["id": .string(row.id)], content: row.text.map { [PMNode(type: "text", text: $0)] }),
                ])])
            })])
        }
        let engine = FakeDocumentEngine(document: table([("a", "Eins"), ("b", "Zwei")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let cell = try #require(model.node(at: [0, 0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0, 0], node: cell), node: cell)
        engine.tableFocus = [0, 1, 0]
        engine.whileInserting = {
            engine.sendDocument()  // an event from before the new row
            engine.document = table([("a", "Eins"), ("c", nil), ("b", "Zwei")])
        }

        await model.editTable(.insertRowBelow)
        engine.sendDocument()  // the new row's own document event

        let command = try #require(engine.tableCommands.first)
        #expect(command.target == .id("a", path: [0, 0, 0, 0]) && command.cell == [0, 0] && command.command == ["name": "addRowAfter"])
        #expect(model.active?.ref == NodeRef(path: [0, 1, 0, 0], id: "c"))
    }

    /// A table action never leaves the cursor on a list (quote, image …) that starts a cell: typing rewrote that block
    /// from the editor's text, and each Backspace took a list item. A header row keeps the cursor in its paragraph; a
    /// deleted row moves it into the list of the next one.
    @Test(.timeLimit(.minutes(1)), arguments: [DocumentModel.TableEdit.toggleHeaderRow, .deleteRow])
    func tableEditFocusesOnlyText(edit: DocumentModel.TableEdit) async throws {
        func row(_ id: String, _ text: String, header: Bool = false) -> PMNode {
            PMNode(type: "tableRow", content: [PMNode(type: header ? "tableHeader" : "tableCell", content: [PMNode(type: "bulletList", content: [
                PMNode(type: "listItem", content: [PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])]),
            ])])])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "table", content: [row("a", "Eins"), row("b", "Zwei")])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let line = try #require(model.node(at: [0, 0, 0, 0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0, 0, 0, 0], node: line), node: line)
        let rows = edit == .deleteRow ? [row("b", "Zwei")] : [row("a", "Eins", header: true), row("b", "Zwei")]
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [PMNode(type: "table", content: rows)]) }

        await model.editTable(edit)

        #expect(model.active?.type == "paragraph")
        #expect(model.active?.ref.id == (edit == .deleteRow ? "b" : "a"))
        model.activeText.append(AttributedString("x"))
        model.activeTextChanged()
        await model.flush()
        #expect(!engine.saved.contains { $0.type == "bulletList" })
    }

    /// Floating "+" → Date when its paragraph at the end can't be inserted: the date must not turn up later in a block
    /// the cursor moves to (here the line after a Return).
    @Test(.timeLimit(.minutes(1))) func failedEndInsertDropsInlineCommand() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins")]))
        engine.failsNextInsert = true
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        model.performAtEnd(.date)
        while engine.failsNextInsert { try await Task.sleep(for: .milliseconds(10)) }
        let first = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: first), node: first)
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]) }
        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let new = try #require(model.active?.ref)
        model.editorFocusChanged(true, instance: UUID(), ref: new)  // when an inline command would run

        #expect(new == NodeRef(path: [1], id: "b"))
        #expect(String(model.activeText.characters).isEmpty)
        #expect(engine.enters.map(\.node.plainText) == ["Eins"])
    }

    /// Floating "+" → Date: the date goes into the new paragraph at the end once its editor has focus, not before (an
    /// emoji keyboard or sheet opened sooner would take that focus away), and only into that paragraph.
    @Test(.timeLimit(.minutes(1))) func endInlineCommandWaitsForItsEditorsFocus() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        model.performAtEnd(.date)
        while model.active == nil { try await Task.sleep(for: .milliseconds(10)) }
        let end = NodeRef(path: [1], id: "b")
        #expect(model.active?.ref == end)
        try await Task.sleep(for: .milliseconds(100))
        #expect(String(model.activeText.characters).isEmpty)

        model.editorFocusChanged(true, instance: UUID(), ref: NodeRef(path: [0], id: "a"))
        #expect(String(model.activeText.characters).isEmpty)
        model.editorFocusChanged(true, instance: UUID(), ref: end)
        let date = String(model.activeText.characters)
        #expect(!date.isEmpty)
        // Once only: focus coming back (after a sheet) adds nothing.
        model.editorFocusChanged(true, instance: UUID(), ref: end)
        #expect(String(model.activeText.characters) == date)
    }

    /// A change the engine refuses without a reason (e.g. at a block a collaborator just deleted): the page says it
    /// wasn't applied until the next change goes through.
    @Test func failedChangeShowsMessageUntilOneApplies() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        engine.failsNextInsert = true
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        await model.insertBlocks([PMNode(type: "horizontalRule")], placement: .end, focus: nil)
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
        await model.insertBlocks([PMNode(type: "horizontalRule")], placement: .end, focus: nil)
        #expect(model.errorMessage == nil)
    }

    /// The cursor after an insert goes where the engine put the new blocks. The page's copy lags behind a collaborator who
    /// removed a block above meanwhile: counted there, the cursor went into the paragraph after the new one, and the next
    /// words with it.
    @Test func insertFocusesWhereTheEnginePutTheBlocks() async throws {
        func paragraph(_ id: String, _ text: String = "") -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.isEmpty ? nil : [PMNode(type: "text", text: text)])
        }
        let line = paragraph("a", "Zeile")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("z", "Weg"), line]))
        let model = try Self.model(engine)
        // The engine's page once the divider is in: the block above gone, a paragraph a collaborator added below.
        engine.document = PMNode(type: "doc", content: [line, PMNode(type: "horizontalRule"), paragraph("new"), paragraph("y", "Danach")])
        await model.insertBlocks([PMNode(type: "horizontalRule")], placement: .replaceOrAfter(NodeRef(path: [1], node: line)), focus: .after)
        #expect(engine.inserted.map(\.node.type) == ["horizontalRule", "paragraph"])
        #expect(model.active?.ref.id == "new")
    }

    /// The engine goes while a block just left is saved (its web process ended): the block keeps its input, which goes
    /// in once the engine is back, and nothing says "could not be applied". It counted as refused, and the text was gone.
    @Test(.timeLimit(.minutes(1))) func unavailableEngineKeepsTheInputOfALeftBlock() async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", "Zwei")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let first = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()

        engine.savesUnavailable = true
        let second = try #require(model.node(at: [1]))
        model.activate(NodeRef(path: [1], node: second), node: second)
        while engine.saved.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(model.node(at: [0])?.plainText == "Eins!")
        #expect(model.errorMessage == nil)

        engine.savesUnavailable = false
        engine.sendDocument()  // the reopened engine's first document
        while engine.saved.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.map(\.plainText) == ["Eins!", "Eins!"])
        #expect(engine.bases.last??.plainText == "Eins")
    }

    /// Undo with nothing to undo says so; the button did nothing without a word. No engine says nothing (its restart
    /// shows in the status).
    @Test func refusedUndoSaysSo() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph")]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()

        engine.historyResult = .refused
        await model.undo()
        #expect(model.notice == String(localized: "Nothing to undo."))
        model.notice = nil
        await model.redo()
        #expect(model.notice == String(localized: "Nothing to redo."))
        model.notice = nil
        engine.historyResult = .unavailable
        await model.undo()
        #expect(model.notice == nil)
    }

    /// A letter typed while an undo is on its way: its save starts from the line before the letter, so the engine puts the
    /// letter onto the undone line. The save named the line with the letter as its base, and the letter was gone.
    @Test func aLetterTypedDuringAnUndoStays() async throws {
        func line(_ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("Eins zwei")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("Eins zwei")), node: line("Eins zwei"))
        engine.whileReading = {
            engine.whileReading = nil
            engine.document = PMNode(type: "doc", content: [line("Eins")])
            model.activeText.append(AttributedString("!"))
            model.activeTextChanged()
        }

        await model.undo()
        await model.flush()

        #expect(engine.saved.last?.plainText == "Eins zwei!")
        #expect(engine.bases.last??.plainText == "Eins zwei")
    }

    /// Also in a line with a link: the engine's has a `rel` the app's leaves out, which is no change of the line.
    @Test func aLetterTypedDuringAnUndoStaysBehindALink() async throws {
        func line(_ text: String, rel: Bool) -> PMNode {
            let link = PMMark(type: "link", attrs: rel ? ["href": "https://a.example", "rel": "noopener"] : ["href": "https://a.example"])
            return PMNode(type: "paragraph", attrs: ["id": "a"], content: [
                PMNode(type: "text", marks: [link], text: "Link"), PMNode(type: "text", text: text),
            ])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line(" eins zwei", rel: false)]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line(" eins zwei", rel: false)), node: line(" eins zwei", rel: false))
        engine.whileReading = {
            engine.whileReading = nil
            engine.document = PMNode(type: "doc", content: [line(" eins", rel: true)])
            model.activeText.insert(AttributedString("!"), at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 5))
            model.activeTextChanged()
        }

        await model.undo()
        await model.flush()

        #expect(engine.saved.last?.plainText == "Link !eins zwei")
        #expect(engine.bases.last??.plainText == "Link eins zwei")
    }

    /// Where the engine can't put the input onto the undone block, it would take the typed line whole and the undo back: the
    /// block changed its type or the very text typed in, or, without an id, another one may be in its place. There the
    /// undo counts: the save names the line with the letter as its base, so the engine changes nothing.
    @Test func anUndoStaysWhereTheInputDoesntFitIt() async throws {
        func block(_ type: String, _ text: String, id: String? = "a", bold: Bool = false) -> PMNode {
            PMNode(type: type, attrs: id.map { ["id": .string($0)] },
                   content: [PMNode(type: "text", marks: bold ? [PMMark(type: "bold")] : nil, text: text)])
        }
        let cases = [
            ("type", block("heading", "Eins zwei"), block("paragraph", "Eins zwei")),
            ("same text", block("paragraph", "Eins zwei drei"), block("paragraph", "Eins drei")),
            ("same marks", block("paragraph", "Eins zwei drei", bold: true), block("paragraph", "Eins zwei drei")),
            ("no id", block("codeBlock", "Eins zwei drei", id: nil), block("codeBlock", "Null", id: nil)),
        ]
        for (name, before, undone) in cases {
            let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [before]))
            let model = try Self.model(engine)
            model.activate(NodeRef(path: [0], node: before), node: before)
            engine.whileReading = {
                engine.whileReading = nil
                engine.document = PMNode(type: "doc", content: [undone])
                let index = model.activeText.characters.index(model.activeText.startIndex, offsetBy: 7)
                model.activeText.insert(AttributedString("!", attributes: model.activeText.runs.first?.attributes ?? .init()), at: index)
                if before.type == "codeBlock" { model.activeCodeChanged() } else { model.activeTextChanged() }
            }

            await model.undo()
            await model.flush()

            #expect(engine.saved.last?.children == engine.bases.last??.children, "\(name)")
        }
    }

    /// Checking a task reaches a task item only (by path alone it set `checked` on whatever block a collaborator moved
    /// there), and a refusal is said; it used to go unanswered.
    @Test func refusedTaskCheckSaysSo() async throws {
        let item = PMNode(type: "taskItem", attrs: ["checked": false], content: [PMNode(type: "paragraph", attrs: ["id": "a"])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "taskList", content: [item])]))
        let model = try Self.model(engine)
        engine.attributesResult = .refused

        await model.toggleTask(itemPath: [0, 0])

        #expect(engine.attributeTargets == [.path([0, 0], type: "taskItem")])
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
    }

    /// A conversion the engine refuses (the line is gone, or what it turns into doesn't fit there by now): the page says
    /// so. Converting ends editing the line first, as it did.
    @Test func refusedConversionSaysSo() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)

        await model.convert(NodeRef(path: [0], node: line), to: .quote)

        #expect(engine.converted.first?.target == .id("a") && engine.converted.first?.kind == "quote")
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
        #expect(model.active == nil)
    }

    /// A collaborator's edit that lands between reading a block and replacing it (a card or mention in a line's place):
    /// the engine refuses the replacement, and the page says so instead of overwriting the edit.
    @Test func structuralEditIsRefusedWhenTheBlockChanged() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list("bulletList", ["Eins", "Zwei"])]))
        let model = try Self.model(engine)
        engine.collaboratorEdit = { engine.document = PMNode(type: "doc", content: [Self.list("bulletList", ["Eins", "Zwei!"])]) }
        let list = try #require(model.node(at: [0]))

        await model.replace(NodeRef(path: [0], node: list), withNodes: [PMNode(type: "paragraph")])

        #expect(engine.expectations.last == Self.list("bulletList", ["Eins", "Zwei"]))
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
    }

    private static func list(_ type: String, _ items: [String]) -> PMNode {
        PMNode(type: type, content: items.enumerated().map { index, text in
            PMNode(type: "listItem", content: [
                PMNode(type: "paragraph", attrs: ["id": .string("i\(index)")], content: [PMNode(type: "text", text: text)]),
            ])
        })
    }

    /// An inline item lands at the cursor, also at the very start of a block: "/datum" typed before "Hallo", or the "+"
    /// menu with the cursor there. Up to 1.0 it went after the first character, as if each text still began with the
    /// invisible character the editor had before it became one editor for the whole page.
    @Test(arguments: [false, true]) func inlineItemAtTheStartOfABlock(fromSlash: Bool) throws {
        let paragraph = PMNode(type: "paragraph", content: [PMNode(type: "text", text: "Hallo")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        if fromSlash {
            model.activeText.insert(AttributedString("/datum"), at: model.activeText.startIndex)
            model.activeSelection = AttributedTextSelection(
                insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 6))
            model.activeTextChanged()
            #expect(model.slashQuery == "datum")
        } else {
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.startIndex)
        }
        model.perform(.date)
        #expect(String(model.activeText.characters) == Date.now.formatted(.dateTime.day().month(.wide).year()) + "Hallo")
    }

    /// The menus offer blocks where the engine says they fit, where they'd go. "/" in a synced block puts them after its
    /// line, inside it, which holds no page breaks, databases or synced blocks; "+" after the synced block, where they all
    /// fit. The app's own copy of the rules offered page breaks and databases there.
    @Test(.timeLimit(.minutes(1))) func menusOfferBlocksWhereTheEngineSaysTheyFit() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "s"], content: [PMNode(type: "text", text: "Synced")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "transclusionSource", attrs: ["id": "t"], content: [line]),
        ]))
        let notInSyncedBlocks: Set<String> = ["pageBreak", "base", "transclusionSource", "transclusionReference"]
        engine.fitting = { place, nodes in place.target != .id("s") || !nodes.contains { notInSyncedBlocks.contains($0.type) } }
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0, 0], node: line), node: line)
        while model.answers == nil { try await Task.sleep(for: .milliseconds(10)) }

        model.togglePlusMenu()
        #expect(model.insertMatches.contains(.pageBreak) && model.insertMatches.contains(.base))
        model.togglePlusMenu()
        model.activeText.append(AttributedString(" /"))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        #expect(model.slashQuery == "")
        let offered = model.insertMatches
        #expect(!offered.contains(.pageBreak) && !offered.contains(.base) && !offered.contains(.kanban) && !offered.contains(.syncedBlock))
        #expect(offered.contains(.block(.table)) && offered.contains(.block(.divider)) && offered.contains(.date))
        let places = engine.fitQuestions.map(\.place)
        #expect(places.contains(BlockPlace(target: .id("s"), position: .after)) && places.contains(BlockPlace(target: .id("t"), position: .after)))
    }

    /// A formula's and an embed's sheet find their block by its place, as it has no id. Where a collaborator put another one
    /// there meanwhile, they find it where it is now; it took the other one. With the block gone, or with two alike, they
    /// change, copy and delete nothing, and the page says so.
    @Test(arguments: ["there", "moved", "gone", "twice"]) func sheetFindsItsBlockWhereItIsNow(case now: String) async throws {
        func formula(_ text: String) -> PMNode { PMNode(type: "mathBlock", attrs: ["text": .string(text)]) }
        let embed = PMNode(type: "embed", attrs: ["src": "https://example.com/a", "provider": "iframe"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [formula("a"), formula("b"), embed]))
        let model = try Self.model(engine)
        let ref = NodeRef(path: [1], node: formula("b")), embedRef = NodeRef(path: [2], node: embed)
        let documents = ["moved": [formula("neu"), formula("a"), formula("b"), embed], "gone": [formula("neu"), formula("a"), formula("c")],
                         "twice": [formula("neu"), formula("a"), formula("b"), formula("b"), embed, embed]]
        if let blocks = documents[now] {
            engine.sendDocument(PMNode(type: "doc", content: blocks))
            await until { model.document.children == blocks }
        }
        #expect(model.takes(.mathBlock(.edit(ref, was: formula("b")), latex: "b")) == ["there", "moved"].contains(now))
        #expect(model.takes(.embed(.edit(embedRef, was: embed), provider: .iframe, link: "")) == ["there", "moved"].contains(now))
        model.applyMathBlock("c", slot: .edit(ref, was: formula("b")))
        model.duplicateMathBlock(ref, was: formula("b"))
        model.applyMathBlock(nil, slot: .edit(ref, was: formula("b")))
        model.applyEmbed(provider: .iframe, link: "https://example.com/b", slot: .edit(embedRef, was: embed))
        try await Task.sleep(for: .milliseconds(50))
        let found = ["there": 1, "moved": 2][now]
        #expect(engine.attributeValues == (found == nil ? [] : [["text": "c"], ["src": "https://example.com/b"]]))
        #expect(engine.attributeTargets == (found.map { [.path([$0], type: "mathBlock"), .path([$0 + 1], type: "embed")] } ?? []))
        #expect(engine.inserted.map(\.target) == (found.map { [.path([$0], type: "mathBlock")] } ?? []))
        #expect(engine.deleted == (found.map { [.path([$0], type: "mathBlock")] } ?? []))
        #expect((found == nil) == (model.errorMessage != nil))
    }

    /// "/" in a table cell puts a block into the cell when a cell holds it, in an empty line's place or after a line with
    /// text, and below the table when it doesn't (a divider), or when it is a table, which a callout in a cell would hold.
    /// Every block but text went below the table.
    @Test(.timeLimit(.minutes(1)), arguments: ["", "Text "]) func slashInACellPutsABlockThereWhereItFits(typed: String) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "c"], content: typed.isEmpty ? [] : [PMNode(type: "text", text: typed)])
        let table = PMNode(type: "table", content: [PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: [line])])])
        func slash(_ command: InsertCommand) async throws -> FakeDocumentEngine {
            let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [table]))
            engine.fitting = { place, nodes in place.target != .id("c") || nodes.allSatisfy { ["paragraph", "subpages", "table"].contains($0.type) } }
            let model = try Self.model(engine)
            model.activate(NodeRef(path: [0, 0, 0, 0], node: line), node: line)
            while model.answers == nil { try await Task.sleep(for: .milliseconds(10)) }
            model.activeText.append(AttributedString("/"))
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
            model.activeTextChanged()
            #expect(model.insertMatches.contains(command))
            model.perform(command)
            while engine.inserted.isEmpty && engine.replacedWith.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            return engine
        }
        let fitting = try await slash(.subpages)
        #expect((typed.isEmpty ? fitting.replacedWith.first : fitting.inserted.map(\.node))?.map(\.type) == ["subpages", "paragraph"])
        #expect(typed.isEmpty || fitting.inserted.first?.target == .id("c"))
        for (command, type) in [(InsertCommand.block(.divider), "horizontalRule"), (.block(.table), "table")] {
            let below = try await slash(command)
            #expect(below.inserted.first?.node.type == type && below.inserted.first?.target == .path([0], type: "table"))
        }
    }

    /// An upload started with "/" whose line is gone when it finishes, such as the row of its cell, goes beside the block
    /// that held the line; it went to the page's end. Where the footnotes are at that place now, it goes before them.
    @Test(arguments: [false, true]) func uploadWhoseLineIsGoneStaysThere(footnotes: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "c"]), end = PMNode(type: "paragraph", attrs: ["id": "e"], content: [PMNode(type: "text", text: "Ende")])
        func table(_ cell: [PMNode]) -> PMNode { PMNode(type: "table", content: [PMNode(type: "tableRow", content: [PMNode(type: "tableCell", content: cell)])]) }
        let notes = PMNode(type: "footnotes", content: [PMNode(type: "footnote", content: [PMNode(type: "paragraph")])])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: footnotes ? [end, line, notes] : [table([line]), end]))
        let model = try Self.model(engine)
        model.requestMedia(.images, placement: .replaceOrAfter(NodeRef(path: footnotes ? [1] : [0, 0, 0, 0], node: line)))
        let target = model.takeMediaTarget()
        let after = footnotes ? [end, notes] : [table([PMNode(type: "paragraph", attrs: ["id": "n"])]), end]
        engine.sendDocument(PMNode(type: "doc", content: after))
        await until { model.document.children == after }

        await model.insertUploads([Attachment(id: "i", fileName: "i.png", mimeType: "image/png")], to: target)

        #expect(engine.inserted.map(\.target) == [footnotes ? nil : .path([0], type: "table")])
        #expect(engine.inserted.map(\.position) == [.after])
    }

    /// "/Database" where a database doesn't fit creates no database page on the server (it did, before its block
    /// failed to go in) and says why.
    @Test(.timeLimit(.minutes(1))) func databaseIsCreatedOnlyWhereItFits() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "s"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "transclusionSource", attrs: ["id": "t"], content: [line]),
        ]))
        engine.fitting = { _, nodes in !nodes.contains { $0.type == "base" } }
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        var created = 0
        model.dependencies.canCreateBases = true
        model.dependencies.createBase = { _ in
            created += 1
            return "base"
        }
        engine.sendDocument()
        model.activate(NodeRef(path: [0, 0], node: line), node: line)
        model.perform(.base)
        while model.notice == nil && created == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(created == 0 && model.notice == String(localized: "This can't be placed there."))
        #expect(engine.inserted.isEmpty && engine.replacedWith.isEmpty)
    }

    /// A database the server creates while the user writes in a code block below its place ends that block's editing
    /// when it goes in, with what was typed saved first; the cursor then goes to the line after the database, if there
    /// is one. Saved after the database went in, by a path that named the database by then, the input was refused; left
    /// open until the cursor moved, the code block lost it.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func databaseCreatedWhileWritingCodeBelowSavesItFirst(lineAfter: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Notizen")])
        let after = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Weiter")])
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let below = lineAfter ? [after, code] : [code]
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line] + below))
        let model = try Self.model(engine)
        var answer: CheckedContinuation<String, Never>?
        model.dependencies.canCreateBases = true
        model.dependencies.createBase = { _ in await withCheckedContinuation { answer = $0 } }
        var savedBeforeBase: [String]?
        engine.whileInserting = {
            guard !engine.inserted.isEmpty, savedBeforeBase == nil else { return }
            savedBeforeBase = engine.saved.map(\.plainText)
            engine.document = PMNode(type: "doc", content: [line, PMNode(type: "base", attrs: ["pageId": "base"])] + below)
        }
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.perform(.base)
        while answer == nil { try await Task.sleep(for: .milliseconds(10)) }
        // While the server creates it, the user taps the code block and types.
        model.activate(NodeRef(path: [below.count], node: code), node: code)
        model.activeCode += "2"
        model.activeCodeChanged()

        answer?.resume(returning: "base")
        while model.isCreatingBase { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.inserted.map(\.node.type) == ["base"])
        #expect(savedBeforeBase == ["let x = 12"])
        #expect(model.active?.ref.id == (lineAfter ? "b" : nil))
    }

    /// A user mention shows as "@label": with the cursor right after it (its space deleted) the mention list stays
    /// closed, so a pick can't replace the mention; a typed "@" still opens the list.
    @Test func mentionListIgnoresExistingMention() throws {
        let mention = PMNode(type: "mention", attrs: ["id": "m", "label": "Grace", "entityType": "user", "entityId": "u"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [mention, PMNode(type: "text", text: " ")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)

        model.activeText.characters.removeLast()  // Backspace over the space
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        #expect(model.mentionQuery == nil)

        model.activeText.append(AttributedString(" @Ed"))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        #expect(model.mentionQuery == "Ed")
    }

    /// Return inserts a paragraph that is gone again at once (a collaborator deleted it): a block that later lands at
    /// that place doesn't jump into editing.
    @Test(.timeLimit(.minutes(1))) func vanishedNewBlockLeavesNoCursorWish() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: first), node: first)
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [first]) }  // the new paragraph is gone

        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        engine.document = PMNode(type: "doc", content: [first, PMNode(type: "paragraph", attrs: ["id": "x"])])
        engine.sendDocument()

        #expect(model.active?.ref != NodeRef(path: [1], id: "x"))
    }

    /// A refused save of a block no longer edited drops its text: it doesn't stay over the saved block, nor go into
    /// another block that takes its place later. The error stays.
    @Test(.timeLimit(.minutes(1))) func refusedSaveOfALeftBlockDropsItsText() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        engine.refusesSaves = true
        model.activate(NodeRef(path: [1], node: second), node: second)
        while model.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(model.document.children.first?.plainText == "Eins")
        #expect(model.errorMessage != nil)
    }

    /// A refused save of the block still edited keeps its text when a collaborator's block went in above it meanwhile:
    /// its path changed, and it counted as left, so the text went.
    @Test(.timeLimit(.minutes(1))) func refusedSaveKeepsTheTextOfABlockMovedMeanwhile() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let theirs = PMNode(type: "paragraph", attrs: ["id": "x"], content: [PMNode(type: "text", text: "Neu oben")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        engine.refusesSaves = true
        engine.whileInserting = { engine.sendDocument(PMNode(type: "doc", content: [theirs, first])) }

        await model.flush()

        #expect(model.errorMessage != nil)
        #expect(String(model.activeText.characters) == "Eins neu")
        #expect(model.node(at: [1])?.plainText == "Eins neu")
    }

    /// A block left before its last keys were saved (↓ right after typing, a tap elsewhere, the keyboard closed) shows
    /// them at once, and a tap straight back edits them. It showed its text from before them until the save's document
    /// came back, and editing it again in that time started from there, so the rebase misplaced what was typed then.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aLeftBlockShowsItsLastKeysAtOnce(endsEditing: Bool) async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hello wor")])
        let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
        let model = try Self.model(engine)
        model.dependencies.clock = TestClock()
        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeText.append(AttributedString("ld"))
        model.activeTextChanged()

        if endsEditing { model.deactivate() } else { model.activate(NodeRef(path: [1], node: second), node: second) }
        #expect(model.node(at: [0])?.plainText == "Hello world")

        let left = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: left), node: left)
        #expect(String(model.activeText.characters) == "Hello world")
        while engine.saved.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.map(\.plainText) == ["Hello world"])
    }

    /// Return the engine refuses (its line is gone or changed meanwhile) leaves the line as typed, without the line break,
    /// and says so until a later save succeeds; saved at once, the line hid the message.
    @Test(.timeLimit(.minutes(1))) func refusedReturnKeepsTheLineAndSaysSo() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "EinsZwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: first), node: first)
        engine.enterResult = .refused
        model.activeText.insert(AttributedString("\n"), at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
        model.activeTextChanged()
        while model.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.errorMessage != nil)
        #expect(String(model.activeText.characters) == "EinsZwei" && model.active?.ref.id == "a")

        model.activeText.append(AttributedString("x"))
        model.activeTextChanged()
        await model.flush()
        #expect(model.errorMessage == nil)
        #expect(engine.saved.last?.plainText == "EinsZweix")
    }

    /// Pasted lines the engine refuses or can't take stay in the line without their line breaks, as after a refused
    /// Return, and a letter typed while they were on their way stays too, as it does after a Return. The line was set
    /// back to the pasted text, and the letter was gone.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], ["A\nB\nC", "\n"])
    func letterTypedWhileRefusedLinesWaitStays(unavailable: Bool, pasted: String) async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "xyz")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.dependencies.clock = TestClock()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        engine.enterResult = unavailable ? .unavailable : .refused
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let isReturn = pasted == "\n"

        let text = model.activeText.characters
        model.activeText.insert(AttributedString(pasted), at: text.index(text.startIndex, offsetBy: 2))
        model.activeTextChanged()
        while engine.enteredLines.isEmpty && engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // The editor shows the first line meanwhile.
        #expect(String(model.activeText.characters) == (isReturn ? "xy" : "xyA"))
        model.activeText.append(AttributedString("q"))
        model.activeTextChanged()
        answers = true
        while model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(10)) }

        let kept = isReturn ? "xyqz" : "xyAqBCz"
        #expect(String(model.activeText.characters) == kept)
        // As the editor reports the change.
        model.activeTextChanged()
        await model.flush()
        #expect(engine.saved.last?.plainText == kept)
    }

    /// Lines pasted into a toggle's title that the engine refuses go back where they were pasted, before what was after
    /// the cursor, and text typed meanwhile stays where it went, at the title's start or end. Typed at the end and ending
    /// like what was after the cursor ("Hotel" after "tel"), it took the lines in: "TiAtelHo" + "B" + "tel".
    @Test(.timeLimit(.minutes(1)), arguments: [("q", false, "qTiABtel"), ("q", true, "TiABtelq"), ("Hotel", true, "TiABtelHotel")])
    func letterTypedWhileRefusedTitleLinesWaitStays(typed: String, atEnd: Bool, kept: String) async throws {
        let title = PMNode(type: "detailsSummary", content: [PMNode(type: "text", text: "Titel")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [
            PMNode(type: "details", attrs: ["open": .bool(true)], content: [title, PMNode(type: "detailsContent", content: [PMNode(type: "paragraph")])]),
        ]))
        let model = try Self.model(engine)
        model.dependencies.clock = TestClock()
        model.activate(NodeRef(path: [0, 0], node: title), node: title)
        engine.enterResult = .refused
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 2))

        #expect(model.pasteLink("A\nB"))
        while engine.enteredLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // The title keeps what was after the cursor meanwhile.
        #expect(String(model.activeText.characters) == "TiAtel")
        if atEnd {
            model.activeText.append(AttributedString(typed))
        } else {
            model.activeText.insert(AttributedString(typed), at: model.activeText.startIndex)
        }
        model.activeTextChanged()
        answers = true
        while model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(10)) }

        #expect(String(model.activeText.characters) == kept)
    }

    /// Going to the background keeps the unsent changes with the input typed last: iOS may end the app there.
    @Test(.timeLimit(.minutes(1))) func backgroundSaveCommitsInputFirst() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hello")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await model.saveUnsentChanges()
        #expect(engine.saved.map(\.plainText) == ["Hello!"])
        #expect(engine.lifecycle == ["save after 1"])
    }

    /// The app saves the unsent changes when it becomes inactive and again in the background, and the page may be left
    /// meanwhile: the second save, or the close, waits for the first, as the scheduled save does. Side by side, the first
    /// one's late write of the page could land after the second save dropped what the server had confirmed, and the page
    /// opened offline showed it without its changes; or it kept changes the close had found confirmed.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func backgroundSaveGoesBeforeTheNextSaveOrClose(leaving: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        engine.holdsNextUnsentSave = true
        let first = Task { await model.saveUnsentChanges() }
        while engine.heldUnsentSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        let second = leaving ? model.suspend() : Task { await model.saveUnsentChanges() }
        try await Task.sleep(for: .milliseconds(100))
        engine.heldUnsentSave?.resume()
        await first.value
        await second.value
        #expect(engine.lifecycle == ["save after 0", "saved", leaving ? "close" : "save after 0"])
    }

    /// iOS ends the engine's web process mid-edit: editing ends, the page goes read-only, and the engine reopens it. The
    /// input it hadn't saved goes in once the engine is back; it used to be lost.
    @Test(.timeLimit(.minutes(1))) func endedEngineOpensAgainWithTheInput() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let document = PMNode(type: "doc", content: [first])
        let engine = FakeDocumentEngine(document: document)
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        // As the web engine does: it closes, then reports it, and takes nothing, also not the save on leaving the block.
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        engine.onTerminated?()
        #expect(model.active == nil)
        #expect(!model.isEditable)
        while engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        engine.savesUnavailable = false
        engine.sendDocument(document)  // the reopened engine's first document
        #expect(engine.opened == ["p"])
        #expect(model.isEditable)
        while engine.saved.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.map(\.plainText) == ["Eins neu", "Eins neu"])
    }

    /// Two saves of a line are under way as the engine's web process ends, in the order they fail and with the end told
    /// before or after. The line goes in on the text from before both: on the first save's, which the engine never had, it
    /// took the words typed first for a collaborator's deletion.
    @Test(.timeLimit(.minutes(1)), arguments: [[0, 1], [1, 0]], [false, true])
    func savesUnderWayAsTheEngineEndsGoInWhole(order: [Int], toldFirst: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let document = PMNode(type: "doc", content: [line])
        let engine = FakeDocumentEngine(document: document)
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        var held: [CheckedContinuation<Void, Never>] = []
        for typed in [" zwei drei", " vier"] {
            engine.holdsNextSave = true
            model.activeText.append(AttributedString(typed))
            model.activeTextChanged()
            while engine.saved.count == held.count { try await Task.sleep(for: .milliseconds(10)) }
            held.append(try #require(engine.heldSave))
        }
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        if toldFirst { engine.onTerminated?() }
        for index in order {
            held[index].resume()
            try await Task.sleep(for: .milliseconds(30))
        }
        if !toldFirst { engine.onTerminated?() }
        while engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        let before = engine.saved.count
        engine.savesUnavailable = false
        engine.sendDocument(document)
        while engine.saved.count == before { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.last?.plainText == "Eins zwei drei vier")
        #expect(engine.bases.last??.plainText == "Eins")
    }

    /// Backspace at a line's start, with letters in the line not saved yet, and the engine's web process ends before it
    /// answers: the lines are apart again, and the letters go in once the engine is back. They were gone without a word.
    /// `reported`: whether SwiftUI has told the page of them by then.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aJoinTheEngineNeverTookKeepsTheInput(reported: Bool) async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let document = PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", "Zwei")])
        let engine = FakeDocumentEngine(document: document)
        engine.plans = BackspacePlans(empty: .remove, text: .join([0]))
        engine.backspaceResult = .unavailable
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [1]))
        model.activate(NodeRef(path: [1], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeText.append(AttributedString(" neu"))
        if reported { model.activeTextChanged() }
        engine.savesUnavailable = true
        #expect(model.backspaceAtStart())
        while model.active != nil || engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.document.children.map(\.plainText) == ["Eins", "Zwei neu"])

        engine.status = .idle
        engine.document = nil
        engine.onTerminated?()
        while engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.savesUnavailable = false
        engine.sendDocument(document)
        await until(timeout: .seconds(5)) { !engine.saved.isEmpty }
        #expect(engine.saved.map(\.plainText) == ["Zwei neu"])
        #expect(engine.bases == [line])
    }

    /// As above for a Backspace the page doesn't show before the engine has done it (a first list item leaves its list), and
    /// the end is told while the key waits: editing ends with nothing left to save.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func aBackspaceUnderWayAsTheEngineEndsKeepsTheInput(toldFirst: Bool, done: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let document = PMNode(type: "doc", content: [line])
        let engine = FakeDocumentEngine(document: document)
        engine.plans = BackspacePlans(empty: .leave, text: .leave)
        engine.backspaceResult = .unavailable
        var answers = false
        engine.backspaceWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        #expect(model.backspaceAtStart())
        while engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        // `done`: the engine did it before it ended. The letters aren't typed a second time.
        let back = done ? PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins neu")])]) : document
        try await Self.engineEndsAndComesBack(engine, with: back, toldFirst: toldFirst) { answers = true }
        #expect(engine.saved.last?.plainText == "Eins neu")
        #expect(engine.bases.last == back.children.first)
    }

    /// Return with letters in the line not saved yet, and the engine's web process ends before it answers: the line is
    /// whole again and goes in on what the engine has. On the line as Return left it, the engine took the letters for a
    /// collaborator's deletion, or the text after the cursor for deleted. `saveUnderWay`: the letters' save was sent first.
    @Test(.timeLimit(.minutes(1)), arguments: [4, 8], [false, true])
    func aReturnTheEngineNeverTookKeepsTheLine(cursor: Int, saveUnderWay: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "EinsZwei")])
        let document = PMNode(type: "doc", content: [line])
        let engine = FakeDocumentEngine(document: document)
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        func type(_ text: String, at offset: Int) {
            model.activeText.insert(AttributedString(text), at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: offset))
            model.activeTextChanged()
        }
        engine.holdsNextSave = saveUnderWay
        type(" neu", at: cursor)
        if saveUnderWay { while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) } }
        let save = engine.heldSave
        type("\n", at: cursor + 4)
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: true) {
            save?.resume()
            answers = true
        }
        #expect(engine.saved.last?.plainText == (cursor == 4 ? "Eins neuZwei" : "EinsZwei neu"))
        #expect(engine.bases.last == line)
    }

    /// What else can happen while that Return is under way: the page saves its input (`flush`), a collaborator's new line
    /// moves the line down, or the engine does the Return before it ends. The line was without the text after the cursor, or
    /// had it a second time. Typed on after a Return the engine did, all of it goes in: twice is better than gone. "older":
    /// the server never got the line's last saves, and its text ends where the cursor was; that isn't the Return done.
    @Test(.timeLimit(.minutes(1)), arguments: ["saved", "moved", "done", "done, typed on", "older"], [false, true])
    func aReturnUnderWayAsTheEngineEndsKeepsTheLine(meanwhile: String, toldFirst: Bool) async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let line = paragraph("a", "EinsZwei")
        var document = PMNode(type: "doc", content: [line])
        let engine = FakeDocumentEngine(document: document)
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeText.insert(AttributedString(" neu\n"), at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        switch meanwhile {
        case "saved":
            engine.savesUnavailable = true
            await model.flush()
        case "moved":
            document = PMNode(type: "doc", content: [paragraph("b", "Darüber"), line])
            engine.sendDocument(document)
            #expect(model.active?.ref.path == [1])
        case "done, typed on":
            for key in ["a", "b", "c"] { #expect(model.heldKeys.take(.text(key))) }
            fallthrough
        default: document = PMNode(type: "doc", content: [paragraph("a", "Eins neu")] + (meanwhile == "older" ? [] : [paragraph("c", "Zwei")]))
        }
        try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: toldFirst, saves: meanwhile != "done") { answers = true }
        if meanwhile == "done, typed on" {
            // The keys go behind a break, which isn't in the plain text.
            #expect(engine.saved.last?.plainText == (toldFirst ? "Eins neuabcZwei" : "Eins neuZweiabc"))
        } else if meanwhile == "done" {
            #expect(model.document.children.map(\.plainText) == ["Eins neu", "Zwei"])
        } else {
            #expect(engine.saved.last?.plainText == "Eins neuZwei")
            #expect(engine.bases.last == (meanwhile == "older" ? document.children.first : line))
        }
    }

    /// Lines pasted while the save of the text before them is under way: that save goes through, then the engine's web
    /// process ends, before or after it said so (`answered`). The lines stay in the line, as where the engine refuses them;
    /// they were gone. Also with a line after it that begins like them: that isn't the paste done.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true], [false, true])
    func pastedLinesUnderWayAsTheEngineEndsStay(lineLikeThem: Bool, answered: Bool) async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let line = paragraph("a", "Eins"), saved = paragraph("a", "Eins neu")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        engine.holdsNextSave = true
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeText.append(AttributedString("\nA\nB"))
        model.activeTextChanged()
        while engine.enteredLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let save = engine.heldSave
        if answered {
            save?.resume()
            try await Task.sleep(for: .milliseconds(50))
        }
        let document = PMNode(type: "doc", content: [saved] + (lineLikeThem ? [paragraph("b", "A")] : []))
        try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: true) {
            if !answered { save?.resume() }
            answers = true
        }
        #expect(engine.saved.last?.plainText == "Eins neuAB")
        #expect(engine.bases.last == saved)
    }

    /// Lines pasted right after letters not saved yet, the last one empty, and the engine takes them before it ends: that
    /// can't be told from the page, so they go in again, but over the line as it is now. On the line as it was before, the
    /// letters came twice as well.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func linesTheEngineTookGoOverTheLineAsItIs(toldFirst: Bool) async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let line = paragraph("a", "Eins"), now = paragraph("a", "Eins neu")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeText.append(AttributedString(" neu\nA\n"))
        model.activeTextChanged()
        while engine.enteredLines.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let document = PMNode(type: "doc", content: [now, paragraph("b", "A"), PMNode(type: "paragraph", attrs: ["id": "c"])])
        try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: toldFirst) { answers = true }
        #expect(engine.saved.last?.plainText == "Eins neuA")
        #expect(engine.bases.last == now)
    }

    /// A Return right after a save that is still under way, and the engine ends with neither done: the line is as it was
    /// before both, which isn't the Return done, though the key left the same text in it.
    @Test(.timeLimit(.minutes(1))) func aLineAsBeforeBothIsNoReturnDone() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let document = PMNode(type: "doc", content: [line])
        let engine = FakeDocumentEngine(document: document)
        var answers = false
        engine.enterWaits = { while !answers { try? await Task.sleep(for: .milliseconds(10)) } }
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        engine.holdsNextSave = true
        model.activeText.append(AttributedString("Zwei"))
        model.activeTextChanged()
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        let save = engine.heldSave
        model.activeText.insert(AttributedString("\n"), at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: true) {
            save?.resume()
            answers = true
        }
        #expect(engine.saved.last?.plainText == "EinsZwei")
        #expect(engine.bases.last == line)
    }

    /// A letter typed and deleted again while the save before it is still under way, with a save of its own sent: the line's
    /// last save is the one without it. `ends`: the engine's web process ends before the second save, and the last one goes
    /// in once it is back.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func aLetterDeletedDuringASlowSaveStaysDeleted(ends: Bool) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        var held: [CheckedContinuation<Void, Never>] = []
        for typed in ["a", "b"] {
            engine.holdsNextSave = true
            model.activeText.append(AttributedString(typed))
            model.activeTextChanged()
            while engine.saved.count == held.count { try await Task.sleep(for: .milliseconds(10)) }
            held.append(try #require(engine.heldSave))
        }
        model.activeText.characters.removeLast()
        model.activeTextChanged()
        held[0].resume()
        try await Task.sleep(for: .milliseconds(30))
        if ends {
            engine.savesUnavailable = true
            await until(timeout: .seconds(5)) { engine.saved.count == 3 }
            let document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Einsab")])])
            try await Self.engineEndsAndComesBack(engine, with: document, toldFirst: true) { held[1].resume() }
            #expect(engine.saved.last?.plainText == "Einsa")
        } else {
            held[1].resume()
            await until(timeout: .seconds(5)) { engine.saved.count == 3 }
            #expect(engine.saved.map(\.plainText) == ["Einsa", "Einsab", "Einsa"])
        }
    }

    /// A letter SwiftUI reports only while the undo right after it saves it: that report's save, 0.4 s later, wrote the
    /// undone letter back.
    @Test(.timeLimit(.minutes(1))) func aLetterReportedDuringAnUndoStaysUndone() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeText.append(AttributedString(" a"))
        model.activeTextChanged()
        model.activeText.append(AttributedString("b"))
        engine.holdsNextSave = true
        let undo = Task { await model.undo() }
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activeTextChanged()
        engine.heldSave?.resume()
        await undo.value
        #expect(String(model.activeText.characters) == "Eins")
        try await Task.sleep(for: .milliseconds(600))
        #expect(engine.saved.map(\.plainText) == ["Eins ab"])
    }

    /// The engine's web process ends, told before or after what was under way fails (`fail`), and the reopened engine sends
    /// `document`; returns with the input saved, or with nothing to save (`saves`).
    private static func engineEndsAndComesBack(_ engine: FakeDocumentEngine, with document: PMNode, toldFirst: Bool,
                                               saves: Bool = true, fail: () -> Void) async throws {
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        if toldFirst { engine.onTerminated?() }
        fail()
        try await Task.sleep(for: .milliseconds(50))
        if !toldFirst { engine.onTerminated?() }
        while engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(50))
        let before = engine.saved.count
        engine.savesUnavailable = false
        engine.sendDocument(document)
        await until(timeout: saves ? .seconds(5) : .milliseconds(200)) { engine.saved.count > before }
        #expect(engine.saved.count == before + (saves ? 1 : 0))
    }

    /// "Open Link" on an integration mention opens only web addresses: Safari's view threw on any other, ending the app.
    @Test func mentionOpensOnlyWebAddresses() {
        func target(_ url: String) -> DocumentModel.MentionTarget {
            DocumentModel.MentionTarget(ref: NodeRef(path: [0], id: "a"), index: 0, url: url, provider: "github")
        }
        #expect(target("https://github.com/o/r/issues/1").webURL != nil)
        for url in ["mailto:a@b.c", "tel:1", "ftp://github.com/x", "javascript:alert(1)", "file:///x", "github.com/o/r", ""] {
            #expect(target(url).webURL == nil, "\(url)")
        }
    }

    /// A refused live connection makes the page read-only with a message; it used to stay at "Connecting…". So does
    /// content the bundled editor would change on opening it (the engine's `bindingChanges`, checked in `pnpm run
    /// check`): the engine closes the page, and the message says the web editor can edit it.
    @Test(arguments: [
        (EngineFailure.connectionRefused, String(localized: "The server refused the live connection. The page is read-only.")),
        (.unsupportedContent, String(localized: "This page has content that this version of the app can't edit yet. You can edit it in the web editor.")),
    ]) func engineFailureMakesThePageReadOnly(failure: EngineFailure, message: String) throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        #expect(model.isEditable)
        engine.onFailure?(failure)
        #expect(!model.isEditable)
        #expect(model.errorMessage == message)
    }

    /// A page the engine can't take shows what the server has, also when that came before the engine said so: it stayed
    /// with the saved copy it began with. A live engine's document is newer than anything loaded.
    @Test func aPageTheEngineCantTakeShowsWhatLoadedLast() throws {
        func doc(_ text: String) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)])])
        }
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        for failure in [EngineFailure.unsupportedContent, .contentStoppedFitting] {
            let engine = FakeDocumentEngine(document: doc("Live"))
            let model = DocumentModel(page: page, initialDocument: doc("Saved"), engine: engine, readOnlyReason: nil)
            model.loaded(doc("Loaded"))
            #expect(model.document.plainText == "Saved", "the engine may still send its own")
            engine.onFailure?(failure)
            #expect(model.document.plainText == "Loaded")
            #expect(model.errorMessage == String(localized: "This page has content that this version of the app can't edit yet. You can edit it in the web editor."))
            model.loaded(doc("Pulled down"))
            #expect(model.document.plainText == "Pulled down")
        }

        // Refused by the server, the text written here isn't sent, and still shows.
        let refused = FakeDocumentEngine(document: doc("Live"))
        let unsent = DocumentModel(page: page, initialDocument: doc("Unsent"), engine: refused, readOnlyReason: nil)
        refused.onFailure?(.connectionRefused)
        unsent.loaded(doc("Loaded"))
        #expect(unsent.document.plainText == "Unsent")

        let engine = FakeDocumentEngine(document: doc("Live"))
        let model = DocumentModel(page: page, initialDocument: doc("Saved"), engine: engine, readOnlyReason: nil)
        model.loaded(doc("Loaded"))
        engine.sendDocument()
        model.loaded(doc("Loaded"))
        engine.onFailure?(.unsupportedContent)
        #expect(model.document.plainText == "Live")
    }

    /// Content that stops fitting while the page is open opens its editor again, each time, and what the page showed last
    /// is there for its next open: the failed engine has no document.
    @Test(.timeLimit(.minutes(1))) func contentThatStopsFittingOpensTheEditorAgain() async throws {
        let shown = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Live")])])
        let engine = FakeDocumentEngine(document: shown)
        let model = try Self.model(engine)
        let owner = LiveDocuments.Owner(server: URL(string: "https://fits.example.com")!, userId: "u")
        model.dependencies.liveOwner = owner
        defer { LiveDocuments.removeAll() }
        for opens in 1...2 {
            engine.document = nil
            engine.status = .idle
            engine.onFailure?(.contentStoppedFitting)
            while engine.opened.count < opens { try await Task.sleep(for: .milliseconds(10)) }
            #expect(LiveDocuments.document(for: "p", owner: owner, newerThan: nil, serverClockOffset: 0)?.plainText == "Live")
            engine.sendDocument(shown)
            #expect(model.isEditable)
        }
    }

    /// Changes the server hasn't confirmed go into the store for unsent changes without leaving the page, 2 s after the
    /// last one: they lived only in the engine's web process until the page left or the app reached the background.
    /// Offline, and on a connection that died without notice, where the engine still says "synced" until it notices (it
    /// was saved only offline). Confirmed, nothing is saved.
    @Test(.timeLimit(.minutes(1)), arguments: [(EngineStatus.disconnected, 1), (.synced, 1), (.synced, 0)])
    func unconfirmedChangesAreKeptWhileThePageStaysOpen(status: EngineStatus, unconfirmed: Int) async throws {
        func doc(_ text: String) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)])])
        }
        let engine = FakeDocumentEngine(document: doc("Hello"))
        engine.status = status
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock
        let line = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await model.flush()
        engine.unconfirmedChanges = unconfirmed
        engine.sendDocument(doc("Hello!"))  // the engine's document event for the change

        await clock.advance(by: .seconds(2))
        // Writing the unsent changes can take longer than the clock's turns of the main actor.
        while unconfirmed > 0, engine.lifecycle.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.lifecycle == (unconfirmed == 0 ? [] : ["save after 1"]))
    }

    /// A deleted inline comment's passage loses its mark on the whole page (the engine's `unsetComment`), and first in
    /// the text being edited, saved: its input would bring the mark back with its next save.
    @Test(.timeLimit(.minutes(1))) func deletedCommentLosesItsMark() async throws {
        let marked = PMNode(type: "paragraph", attrs: ["id": "a"], content: [
            PMNode(type: "text", text: "Vor "),
            PMNode(type: "text", marks: [PMMark(type: "comment", attrs: ["commentId": "c1"])], text: "markiert"),
        ])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [marked]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: marked), node: marked)
        #expect(model.activeText.runs[DocmostAttributes.CommentAttribute.self].contains { $0.0 == "c1" })
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 2))

        await model.removeMarks(ofComment: "c1")
        #expect(Self.selected(model) == [2], "the cursor stays")
        #expect(!model.activeText.runs[DocmostAttributes.CommentAttribute.self].contains { $0.0 != nil })
        #expect(engine.saved.last?.plainText == "Vor markiert")
        #expect(engine.saved.last?.children.allSatisfy { $0.marks?.contains { $0.type == "comment" } != true } == true)
        #expect(engine.unsetComments == ["c1"])

        // Not editing: only the engine's.
        model.deactivate()
        let saves = engine.saved.count
        await model.removeMarks(ofComment: "c2")
        #expect(engine.saved.count == saves)
        #expect(engine.unsetComments == ["c1", "c2"])
    }

    /// Inline code alone takes no comment, no link and no other format, as code takes no other mark: the comment would name
    /// no passage, an address pasted over the code was gone with the next save, and a format showed that no save kept.
    @Test func codeAloneTakesNoOtherMark() throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [
            PMNode(type: "text", text: "run "), PMNode(type: "text", marks: [PMMark(type: "code")], text: "npm"),
        ])
        let model = try Self.model(FakeDocumentEngine(document: PMNode(type: "doc", content: [line])))
        model.canComment = true
        model.activate(NodeRef(path: [0], node: line), node: line)
        let text = model.activeText, code = text.characters.index(text.startIndex, offsetBy: 4)
        model.activeSelection = AttributedTextSelection(range: code..<text.endIndex)
        #expect(!model.canCommentOnSelection)
        #expect(!model.pasteLink("https://example.com/a"), "a plain paste puts the address in the code's place")
        model.handleKey(.link)
        #expect(!model.editsLink)
        model.toggleStrikethrough()
        model.toggleHighlight()
        model.toggleIntent(.stronglyEmphasized)
        #expect(model.activeText == text)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.startIndex)
        #expect(!model.canCommentOnSelection)
        model.activeSelection = AttributedTextSelection(range: model.activeText.startIndex..<model.activeText.endIndex)
        #expect(model.canCommentOnSelection)
        #expect(model.pasteLink("https://example.com/a"))
    }

    /// A comment resolved by someone who may edit the page marks its passage so on the whole page (the engine's
    /// `setCommentResolved`), and first in the text being edited, saved: Docmost marks it only for those who may not edit.
    @Test(.timeLimit(.minutes(1))) func resolvedCommentMarksItsPassage() async throws {
        let marked = PMNode(type: "paragraph", attrs: ["id": "a"], content: [
            PMNode(type: "text", text: "Vor "),
            PMNode(type: "text", marks: [PMMark(type: "comment", attrs: ["commentId": "c1"])], text: "markiert"),
        ])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [marked]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: marked), node: marked)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 2))

        await model.markComment("c1", resolved: true)
        #expect(Self.selected(model) == [2], "the cursor stays")
        #expect(model.activeText.runs[DocmostAttributes.CommentResolvedAttribute.self].contains { $0.0 == true })
        let mark = engine.saved.last?.children.last?.marks?.first { $0.type == "comment" }
        #expect(mark?.attrs?["resolved"] == true)
        #expect(engine.resolvedComments == ["c1": true])

        model.deactivate()
        let saves = engine.saved.count
        await model.markComment("c1", resolved: false)
        #expect(engine.saved.count == saves)
        #expect(engine.resolvedComments == ["c1": false])
    }

    /// Typing on doesn't push the save of unconfirmed changes back: it comes 2 s after the first change not kept, with
    /// the later ones. Pushed back by each document event, typing with pauses under 2 s kept nothing until a longer pause,
    /// and an ended web process or app lost all of it.
    @Test(.timeLimit(.minutes(1))) func typingOnDoesntPushTheUnsentSaveBack() async throws {
        func doc(_ text: String) -> PMNode {
            PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)])])
        }
        let engine = FakeDocumentEngine(document: doc("Hello"))
        engine.status = .disconnected
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock
        engine.unconfirmedChanges = 1
        engine.sendDocument(doc("Hello!"))
        await clock.advance(by: .milliseconds(1500))
        engine.unconfirmedChanges = 2
        engine.sendDocument(doc("Hello!!"))
        #expect(engine.lifecycle.isEmpty)

        await clock.advance(by: .milliseconds(500))
        await until { !engine.lifecycle.isEmpty }
        #expect(engine.lifecycle == ["save after 0"])
        // The next change schedules the next save.
        engine.unconfirmedChanges = 3
        engine.sendDocument(doc("Hello!!!"))
        await clock.advance(by: .seconds(2))
        await until { engine.lifecycle.count >= 2 }
        #expect(engine.lifecycle == ["save after 0", "save after 0"])
    }

    /// Unsent changes the device can't keep (a full disk) put a banner on the page while the server hasn't confirmed
    /// them: they live only in the engine then, lost if the app ends. Only the log said so. It goes once the server has
    /// everything, and for good once a save keeps them.
    @Test(.timeLimit(.minutes(1))) func unsentChangesTheDeviceCantKeepShowABanner() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        engine.unconfirmedChanges = 1
        engine.unsentChangesError = CocoaError(.fileWriteOutOfSpace)
        await model.saveUnsentChanges()
        #expect(model.unsentWarning == String(localized: "Changes can't be kept on this device: its storage is full. Until the server has them, they're lost if the app ends."))

        engine.unconfirmedChanges = 0
        #expect(model.unsentWarning == nil)
        engine.unconfirmedChanges = 1
        #expect(model.unsentWarning != nil)
        engine.unsentChangesError = nil
        await model.saveUnsentChanges()
        #expect(model.unsentWarning == nil)
    }

    /// Unsent changes not kept as their page closes tell the whole app, naming the page: what the server didn't get
    /// went with the engine, and the page's banner is gone with it.
    @Test(.timeLimit(.minutes(1))) func unsentChangesNotKeptOnLeavingTellTheApp() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p","title":"Projektplan"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        var notices: [String] = []
        model.dependencies.postAppNotice = { notices.append($0) }
        engine.unconfirmedChanges = 1
        engine.unsentChangesError = POSIXError(.ENOSPC)
        await model.saveUnsentChanges()
        #expect(model.unsentNotKept != nil)
        model.leave()
        while engine.lifecycle.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.lifecycle == ["save after 0", "close"])
        let title = "Projektplan"
        #expect(notices == [String(localized: "Changes to “\(title)” may be lost: this device's storage is full.")])
        #expect(model.unsentNotKept == nil)
    }

    /// Unsent changes kept as their page is left tell the whole app once, naming the page by its title then: they go out
    /// only once it is open again, and someone who wrote on without network took them for sent.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func unsentChangesKeptOnLeavingTellTheApp(typedJustNow: Bool) async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let (model, notices) = try Self.leavable(engine)
        engine.sendDocument()
        if typedJustNow {
            model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
            model.activeText.append(AttributedString("Neu"))
            model.activeTextChanged()
            engine.unconfirmedChanges = 1
        } else {
            engine.unconfirmedChanges = 1
            engine.sendDocument()
        }
        model.leave(title: "Projektplan")
        await until { engine.lifecycle.contains("close") && !notices.texts.isEmpty }
        let title = "Projektplan"
        #expect(notices.texts == [String(localized: "Not sent yet: changes to “\(title)” go to the server once you open the page again.")])
    }

    /// No such notice where it would be wrong.
    @Test(.timeLimit(.minutes(1))) func otherClosesDontTellOfKeptChanges() async throws {
        let cases: [(String, (DocumentModel, FakeDocumentEngine) async throws -> Void)] = [
            ("confirmed as it closes", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                engine.unconfirmedChanges = 0
                model.leave()
            }),
            ("closed, not left", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                model.suspend()
            }),
            ("back at once", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                model.leave()
                model.resume()
            }),
            ("open again elsewhere", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                model.leave()
                let next = try DocumentModel(page: model.page, initialDocument: nil, engine: FakeDocumentEngine(document: PMNode(type: "doc")), readOnlyReason: nil)
                next.dependencies.liveOwner = model.dependencies.liveOwner
                next.resume()
                await until { engine.lifecycle.contains("close") }
            }),
            ("before the first document", { model, engine in
                engine.unconfirmedChanges = 1
                model.leave()
            }),
            ("only read since it was back, while it connects again", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                engine.unconfirmedChanges = 0
                model.leave()
                await until { engine.lifecycle.contains("close") && !model.isLive }
                engine.status = .idle
                model.resume()
                await until { engine.lifecycle.contains("open") }
                engine.sendDocument()
                engine.unconfirmedChanges = 1
                model.leave()
                await until { engine.lifecycle.filter { $0 == "close" }.count == 2 }
            }),
            ("only read, while it connects again", { model, engine in
                engine.sendDocument()
                engine.unconfirmedChanges = 1
                model.leave()
            }),
            ("write access lost", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                engine.onFailure?(.readOnly)
                model.leave()
            }),
            ("connection refused", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                engine.onFailure?(.connectionRefused)
                model.leave()
            }),
            ("a save before the close, which finds them confirmed", { model, engine in
                engine.unconfirmedChanges = 1
                engine.sendDocument()
                engine.holdsNextUnsentSave = true
                let tells = engine.onUnsentChangesKept
                engine.onUnsentChangesKept = {
                    tells?($0)
                    engine.unconfirmedChanges = 0
                }
                Task { await model.saveUnsentChanges() }
                await until { engine.heldUnsentSave != nil }
                model.leave()
                engine.heldUnsentSave?.resume()
            }),
        ]
        for (name, closes) in cases {
            let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
            let (model, notices) = try Self.leavable(engine)
            try await closes(model, engine)
            await until { engine.lifecycle.contains("close") }
            // What the close says, it says right after.
            try await Task.sleep(for: .milliseconds(20))
            #expect(notices.texts.isEmpty, "\(name)")
        }
    }

    /// The whole app's notices, collected.
    private final class Notices {
        var texts: [String] = []
    }

    /// A page of a signed-in user, with what it tells the whole app.
    private static func leavable(_ engine: FakeDocumentEngine) throws -> (DocumentModel, Notices) {
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p","title":"Alt"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        let notices = Notices()
        model.dependencies.liveOwner = LiveDocuments.Owner(server: URL(string: "https://wiki.example.com")!, userId: UUID().uuidString)
        model.dependencies.postAppNotice = { notices.texts.append($0) }
        return (model, notices)
    }

    /// A full disk is said in words, also behind another error; other failures get the general sentence. Foundation's
    /// own message names the store's file.
    @Test func fullStorageIsSaidInWords() {
        let underlying = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                 userInfo: [NSUnderlyingErrorKey: POSIXError(.ENOSPC) as NSError])
        for error: any Error in [CocoaError(.fileWriteOutOfSpace), POSIXError(.ENOSPC), POSIXError(.EDQUOT), underlying] {
            #expect(UnsentChanges.isOutOfSpace(error), "\(error)")
        }
        for error: any Error in [CocoaError(.fileWriteNoPermission), POSIXError(.EACCES), URLError(.notConnectedToInternet)] {
            #expect(!UnsentChanges.isOutOfSpace(error), "\(error)")
        }
        #expect(UnsentChanges.notKeptWarning(CocoaError(.fileWriteNoPermission))
                == String(localized: "Changes can't be kept on this device. Until the server has them, they're lost if the app ends."))
        let title = "Projektplan"
        #expect(UnsentChanges.mayBeLostNotice(title: title, CocoaError(.fileWriteNoPermission))
                == String(localized: "Changes to “\(title)” may be lost: they couldn't be kept on this device."))
    }

    /// Reopening after a refused live connection closes the engine first, as leaving does: its unsent changes (e.g.
    /// made offline) are kept for the reopened engine, where the reopen threw them away.
    @Test(.timeLimit(.minutes(1))) func reopeningAfterARefusedConnectionClosesFirst() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        engine.status = .failed("permission-denied")
        engine.onFailure?(.connectionRefused)

        model.resume()
        await model.suspend().value

        #expect(engine.lifecycle == ["close", "open", "close"])
    }

    /// Leaving the page while an upload runs keeps its engine open for the upload's insert and closes it after the last
    /// one: the uploads used to end up only in the page's attachments. Back on the page, it stays open.
    @Test(.timeLimit(.minutes(1))) func leavingDuringAnUploadClosesAfterIt() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        let uploads = HeldUploads(model)

        uploads.start()
        uploads.start()
        model.leave()
        #expect(model.isLive)
        try await uploads.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!engine.lifecycle.contains("close"))
        try await uploads.finish()
        while !engine.lifecycle.contains("close") { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.inserted.count == 2)

        engine.status = .idle  // closed, as the real engine is then
        model.resume()
        while !engine.lifecycle.contains("open") { try await Task.sleep(for: .milliseconds(10)) }
        engine.status = .synced
        uploads.start()
        model.leave()
        model.resume()
        try await uploads.finish()
        while !engine.lifecycle.contains("open") { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.lifecycle == ["close", "open"])
    }

    /// An engine that restarts while the page is away for an upload (its web process ended, or an error) still closes
    /// after the upload: the restart counted as the page coming back, and the engine stayed open off-screen.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func leavingDuringAnUploadClosesAfterARestart(error: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        let uploads = HeldUploads(model)

        uploads.start()
        model.leave()
        // As the web engine does: it closes, then reports it.
        engine.status = .idle
        if error { engine.onFailure?(.engineError) } else { engine.onTerminated?() }
        while !engine.lifecycle.contains("open") { try await Task.sleep(for: .milliseconds(10)) }
        engine.status = .synced
        engine.sendDocument()  // the reopened engine's first document
        try await uploads.finish()
        await until { engine.lifecycle.count >= 3 }

        #expect(engine.inserted.count == 1)
        #expect(engine.lifecycle == ["close", "open", "close"])
        #expect(!model.isLive)
    }

    /// Lost write access (Docmost 0.97's `page.permissions`, or a connection the server lets only read) ends editing and
    /// makes the page read-only with a notice, for good: the page stayed editable and showed "Saved" while the server
    /// ignored every edit.
    @Test func lostWriteAccessMakesThePageReadOnly() throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hallo")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        #expect(model.isEditable)

        engine.onFailure?(.readOnly)

        #expect(!model.isEditable)
        #expect(model.active == nil)
        #expect(model.readOnlyReason == .noPermission)
        #expect(model.errorMessage == String(localized: "You can no longer edit this page. Changes the server didn't take stay on this device until you can edit it again."))
    }

    /// What the server hasn't confirmed is there for the page's next model: a verified page locked again after a reconnect
    /// says that it waits for "Edit". Confirmed, nothing waits.
    @Test func unsentDocumentIsThereWhileChangesWait() throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        #expect(model.unsentDocument == nil)
        engine.unconfirmedChanges = 1
        #expect(model.unsentDocument == model.document)
        engine.unconfirmedChanges = 0
        #expect(model.unsentDocument == nil)
    }

    /// A collaborator's change of the block being edited shows in the editor once nothing of the user's is pending, and
    /// the next key builds on it: the old text used to be written back over their sentence.
    @Test(.timeLimit(.minutes(1))) func collaboratorsChangeOfTheActiveBlockShowsAndStays() async throws {
        func paragraph(_ text: String) -> PMNode { PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)]) }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("Hello")]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)

        engine.document = PMNode(type: "doc", content: [paragraph("Hello world")])
        engine.sendDocument()
        while String(model.activeText.characters) != "Hello world" { try await Task.sleep(for: .milliseconds(10)) }
        // The cursor stays before their words, which came after it.
        guard case .insertionPoint(let cursor) = model.activeSelection.indices(in: model.activeText) else {
            Issue.record("no insertion point")
            return
        }
        #expect(model.activeText.characters.distance(from: model.activeText.startIndex, to: cursor) == 5)

        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await model.flush()
        #expect(engine.saved.map(\.plainText) == ["Hello world!"])
    }

    /// A word selected while a collaborator types in the same line stays selected, moved with the text around it. Only
    /// the selection's end was moved, as a cursor, and the selection was gone.
    @Test(.timeLimit(.minutes(1))) func selectionStaysThroughACollaboratorsChange() async throws {
        func paragraph(_ text: String) -> PMNode { PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)]) }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("Hallo Welt")]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: line), node: line)
        let start = model.activeText.characters.index(model.activeText.startIndex, offsetBy: 6)
        model.activeSelection = AttributedTextSelection(range: start..<model.activeText.endIndex)

        // Their words go in right before the selected one.
        engine.document = PMNode(type: "doc", content: [paragraph("Hallo schöne Welt")])
        engine.sendDocument()
        while String(model.activeText.characters) != "Hallo schöne Welt" { try await Task.sleep(for: .milliseconds(10)) }
        guard case .ranges(let ranges) = model.activeSelection.indices(in: model.activeText), let range = ranges.ranges.first else {
            Issue.record("no selection")
            return
        }
        #expect(String(model.activeText[range].characters) == "Welt")
    }

    /// Input still pending when a collaborator's change arrives goes out with the block it was typed on as its base, so
    /// the engine keeps their change (`rebase`); once the engine has both, the editor shows them.
    @Test(.timeLimit(.minutes(1))) func inputPendingDuringACollaboratorsChangeIsSavedOnItsBase() async throws {
        func paragraph(_ text: String) -> PMNode { PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: text)]) }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("Hello")]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0]))
        model.activate(NodeRef(path: [0], node: line), node: line)

        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        engine.document = PMNode(type: "doc", content: [paragraph("Hello world")])
        engine.sendDocument()
        #expect(String(model.activeText.characters) == "Hello!")
        await model.flush()
        #expect(engine.saved.map(\.plainText) == ["Hello!"])
        #expect(engine.bases.map { $0?.plainText } == ["Hello"])

        engine.document = PMNode(type: "doc", content: [paragraph("Hello world!")])  // what the engine made of both
        engine.sendDocument()
        while String(model.activeText.characters) != "Hello world!" { try await Task.sleep(for: .milliseconds(10)) }
    }

    /// A save waits for more input on the model's clock: not before the wait has passed, at once after it. Tests of a save,
    /// or of none, need no real time with it (`TestClock`), and don't pass while the main actor is busy elsewhere.
    @Test(.timeLimit(.minutes(1))) func aSaveWaitsForMoreInputOnTheModelsClock() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock
        model.activate(NodeRef(path: [0], node: line), node: line)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await clock.advance(by: .milliseconds(399))
        #expect(engine.saved.isEmpty)
        await clock.advance(by: .milliseconds(1))
        #expect(engine.saved.map(\.plainText) == ["Eins!"])
    }

    /// Moving the cursor to another block writes nothing back when nothing was typed: the untouched block overwrote
    /// what a collaborator typed there in the next 400 ms.
    @Test(.timeLimit(.minutes(1))) func switchingBlocksWritesNothingBack() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock

        model.activate(NodeRef(path: [0], node: first), node: first)
        model.activeTextChanged()  // the editor reporting the text it was given
        model.activate(NodeRef(path: [1], node: second), node: second)
        model.activeTextChanged()
        await clock.advance(by: .milliseconds(400))

        #expect(engine.saved.isEmpty)
    }

    /// The mention list follows the cursor: set elsewhere without typing, the list closes, and a pick from a list still
    /// showing replaces nothing.
    @Test func mentionListClosesWhenTheCursorMoves() throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hallo")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeText.append(AttributedString(" @An"))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        #expect(model.mentionQuery == "An")
        let suggestion = MentionSuggestion(kind: .user, entityId: "u", title: "Ann", subtitle: nil, icon: nil, avatarUrl: nil, slugId: nil)
        let typed = model.activeText

        // Moved without the selection callback: the list still shows.
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
        model.insertMention(suggestion)
        #expect(model.activeText == typed && model.mentionQuery == nil)

        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeSelectionChanged()
        #expect(model.mentionQuery == "An")
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.startIndex)
        model.activeSelectionChanged()
        #expect(model.mentionQuery == nil)
    }

    /// "@" or "/" typed right before a page mention, the cursor after the mention: the mention isn't a query, so no
    /// list opens whose pick would replace it.
    @Test(arguments: ["@", "/"]) func markBeforeMentionOpensNoList(mark: String) throws {
        let mention = PMNode(type: "mention", attrs: ["id": "m", "label": "Editor-Test", "entityType": "page", "entityId": "e"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "see "), mention])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)

        let beforeMention = model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4)  // "see "
        model.activeText.insert(AttributedString(mark), at: beforeMention)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        #expect(model.mentionQuery == nil)
        #expect(model.slashQuery == nil)
    }

    /// The editor types with the selection's typing attributes, which carry on the link before the cursor: at a link's
    /// end typing continues outside it with the other formats, as on the web; inside the link it stays.
    @Test func typingAtTheEndOfALinkLeavesIt() throws {
        let link = PMMark(type: "link", attrs: ["href": "https://example.com"])
        let paragraph = PMNode(type: "paragraph", content: [
            PMNode(type: "text", marks: [PMMark(type: "bold"), link], text: "site"), PMNode(type: "text", text: " to "),
            PMNode(type: "text", marks: [link], text: "end"),
        ])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        let opened = model.activeText

        // Types "X" at a character offset and returns the marks it is saved with.
        func marks(typingAt offset: Int) throws -> [String] {
            model.activeText = opened
            model.activeSelection = AttributedTextSelection(insertionPoint: opened.characters.index(opened.startIndex, offsetBy: offset))
            model.activeSelectionChanged()
            model.activeText.replaceSelection(&model.activeSelection, withCharacters: "X")
            let saved = DocumentModel.inlines(from: model.activeText, base: .body)
            return try #require(saved.first { $0.text?.contains("X") == true }).marks?.map(\.type) ?? []
        }
        #expect(try marks(typingAt: 2) == ["bold", "link"])  // inside the link
        #expect(try marks(typingAt: 4) == ["bold"])  // at its end, before more text
        #expect(try marks(typingAt: 11) == [])  // at its end, at the end of the paragraph
    }

    /// No `type` (the server snapshot lacks schema defaults) or one the app doesn't know (newer server): both show as
    /// info, as on the web and in the reader, not as the gray "Default".
    @Test func calloutWithoutKnownTypeShowsInfo() {
        #expect(PMNode(type: "callout").calloutKind == .info)
        #expect(PMNode(type: "callout", attrs: ["type": "future"]).calloutKind == .info)
        #expect(PMNode(type: "callout", attrs: ["type": "default"]).calloutKind == .default)
    }

    /// The heading hands its bold font to the model: Cmd-I in its editor (heading font plus italic, as probed in the
    /// editor) saves italic without a bold mark.
    @Test(.timeLimit(.minutes(1))) func headingItalicSavesNoBold() async throws {
        let heading = PMNode(type: "heading", attrs: ["level": 1], content: [PMNode(type: "text", text: "Titel")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [heading]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let ref = NodeRef(path: [0], node: heading)
        model.activate(ref, node: heading)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = UIHostingController(rootView: TextNodeView(model: model, node: heading, ref: ref, isEditing: true))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        while model.activeFont != Font.title.bold() { try await Task.sleep(for: .milliseconds(10)) }

        model.activeText.font = Font.title.bold().italic()
        model.activeTextChanged()
        await model.flush()

        #expect(engine.saved.last?.children.first?.marks == [PMMark(type: "italic")])
    }

    /// A collaborator adds a block above the code block being edited; code blocks have no id, so its old path now names
    /// the divider: editing ends unsaved, since the save would replace the divider.
    @Test(.timeLimit(.minutes(1))) func codeBlockMovedByCollaboratorEndsEditingUnsaved() async throws {
        let divider = PMNode(type: "horizontalRule")
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [divider, code]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let clock = TestClock()
        model.dependencies.clock = clock
        model.activate(NodeRef(path: [1], node: code), node: code)

        model.activeCode += "2"
        model.activeCodeChanged()
        engine.document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"]), divider, code])
        engine.sendDocument()
        await clock.advance(by: .milliseconds(400))  // as long as a save waits for more input

        #expect(model.active == nil)
        #expect(engine.saved.isEmpty)
    }

    /// A join the engine refuses (the block before changed meanwhile), shown at once: editing ends without saving the
    /// shown text, which would put the line's text into the block before a second time, and the page says so.
    @Test(.timeLimit(.minutes(1))) func refusedJoinSaysSo() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
        let model = try Self.model(engine)
        engine.plans = BackspacePlans(empty: .join([0]), text: .join([0]))
        model.activate(NodeRef(path: [1], node: second), node: second)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        engine.backspaceResult = .refused

        #expect(model.backspaceAtStart())
        while engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { model.errorMessage != nil }

        #expect(engine.backspaces.first?.node.plainText == "Zwei")
        #expect(engine.saved.isEmpty)
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
        #expect(model.active == nil)
    }

    /// A join shown at once that the engine doesn't do (a collaborator changed the page around the line meanwhile, and
    /// Backspace does nothing there now): editing ends without saving the shown text, as for a refused one.
    @Test(.timeLimit(.minutes(1))) func joinTheEngineDoesOtherwiseEndsEditing() async throws {
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
        let model = try Self.model(engine)
        let clock = TestClock()
        model.dependencies.clock = clock
        engine.plans = BackspacePlans(empty: .join([0]), text: .join([0]))
        model.activate(NodeRef(path: [1], node: second), node: second)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        engine.backspaceResult = .done(.nothing, cursor: nil)

        #expect(model.backspaceAtStart())
        while engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await clock.advance(by: .milliseconds(400))  // as long as a save waits for more input

        #expect(model.active == nil)
        #expect(engine.saved.isEmpty)
    }

    /// Backspace at a block's start puts the cursor where the two texts meet, counted in the editor's characters: a
    /// mention ("@Alice") or a line break isn't its plain text, and typing landed inside the sentence before. The same
    /// shown at once (the engine said where Backspace goes) and once the engine joined them (it hadn't said yet), where
    /// the engine's place counts as it does.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func joinPutsTheCursorWhereTheTextsMeet(shownAtOnce: Bool) async throws {
        let alice = PMNode(type: "mention", attrs: ["id": "m1", "label": "Alice", "entityType": "user", "entityId": "u1"])
        let bob = PMNode(type: "mention", attrs: ["id": "m2", "label": "Bob", "entityType": "user", "entityId": "u2"])
        func text(_ value: String) -> PMNode { PMNode(type: "text", text: value) }
        let cases: [(previous: [PMNode], current: [PMNode], offset: Int)] = [
            ([text("Call "), alice, text(" about")], [text("the budget")], 17),
            ([text("a"), PMNode(type: "hardBreak"), text("b")], [text("c")], 3),
            ([text("Call "), alice, text(" and "), bob], [], 20),
            ([text("Grüße 👋🏽")], [text("!")], 7),
        ]
        for (previous, current, offset) in cases {
            let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: previous)
            let second = PMNode(type: "paragraph", attrs: ["id": "b"], content: current.isEmpty ? nil : current)
            let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [first, second]))
            let model = try Self.model(engine)
            if shownAtOnce { engine.plans = BackspacePlans(empty: .join([0]), text: .join([0])) }
            let size = previous.reduce(0) { $0 + ($1.text?.utf16.count ?? 1) }
            engine.backspaceResult = .done(.join([0]), cursor: EngineCursor(path: [0], offset: size))
            engine.whileInserting = { engine.document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"], content: previous + current)]) }
            model.activate(NodeRef(path: [1], node: second), node: second)
            if shownAtOnce { while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) } }

            #expect(model.backspaceAtStart())
            while model.active?.ref.path != [0] { try await Task.sleep(for: .milliseconds(10)) }
            #expect(model.cursorRequest == .offset(offset))
        }
    }

    /// Backspace's join shows at once only where the page shows the block the engine names right before the line, as the
    /// engine's answers can come from a document the page doesn't show yet: a collaborator removed the first line, so the
    /// engine's first line is the page's second. The model waits for the engine and puts the cursor where it says.
    @Test(.timeLimit(.minutes(1))) func joinShowsAtOnceOnlyWhereThePageAgrees() async throws {
        func paragraph(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", "Zwei"), paragraph("c", "Drei")]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [2]))
        engine.plans = BackspacePlans(empty: .join([0]), text: .join([0]))  // in the engine's document without "Eins"
        model.activate(NodeRef(path: [2], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        engine.backspaceResult = .done(.join([0]), cursor: EngineCursor(path: [0], offset: 4))
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [paragraph("b", "ZweiDrei")]) }

        #expect(model.backspaceAtStart())
        while engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { model.active?.ref.id == "b" && model.cursorRequest == .offset(4) }

        #expect(model.active?.ref.id == "b")
        #expect(String(model.activeText.characters) == "ZweiDrei")
        #expect(model.cursorRequest == .offset(4))
    }

    /// Backspace in a line the page has empty, which a collaborator typed into meanwhile: the app shows the removal at
    /// once, the engine joins their words into the line before, and the editor there shows them once Backspace is done,
    /// the cursor where the texts meet. The document event came while the key was on its way, and waited for it.
    @Test(.timeLimit(.minutes(1))) func backspaceShowsTheCollaboratorsWordsItJoined() async throws {
        func paragraph(_ id: String, _ text: String?) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph("a", "Eins"), paragraph("b", nil)]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [1]))
        engine.plans = BackspacePlans(empty: .remove, text: .join([0]))
        model.activate(NodeRef(path: [1], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        engine.backspaceResult = .done(.join([0]), cursor: EngineCursor(path: [0], offset: 4))
        engine.whileInserting = {
            // Where the editor puts the cursor the removal asks for (`.end`).
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
            engine.document = PMNode(type: "doc", content: [paragraph("a", "EinsNeu")])
            engine.sendDocument()
        }

        #expect(model.backspaceAtStart())
        while engine.backspaces.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { String(model.activeText.characters) == "EinsNeu" }
        #expect(model.active?.ref.id == "a")
        #expect(String(model.activeText.characters) == "EinsNeu")
        guard case .insertionPoint(let cursor) = model.activeSelection.indices(in: model.activeText) else {
            Issue.record("no insertion point")
            return
        }
        #expect(model.activeText.characters.distance(from: model.activeText.startIndex, to: cursor) == 4)
    }

    /// Code turned into text keeps its lines as line breaks (Engine/tools/conversions-check.ts), and the text doesn't
    /// split into blocks on the next key: its line breaks aren't Return.
    @Test(.timeLimit(.minutes(1))) func textFromCodeKeepsItsLineBreaks() async throws {
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "SELECT *\nFROM t")])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [
            PMNode(type: "text", text: "SELECT *"), PMNode(type: "hardBreak"), PMNode(type: "text", text: "FROM t"),
        ])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [code]))
        let model = try Self.model(engine)
        engine.convertResult = .moved(EngineCursor(path: [0], offset: 15))
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [paragraph]) }

        await model.convert(NodeRef(path: [0], node: code), to: .paragraph)
        #expect(engine.converted.map(\.kind) == ["paragraph"])
        #expect(model.active?.type == "paragraph")
        model.activeText.append(AttributedString("x"))
        model.activeTextChanged()
        await model.flush()

        #expect(engine.enters.isEmpty)
        #expect(engine.saved.last?.children.map(\.type) == ["text", "hardBreak", "text"])
    }

    /// A formula written with Shift-Return stays whole while its paragraph is edited: its line break read as Return split
    /// the paragraph and turned the formula into text.
    @Test(.timeLimit(.minutes(1))) func formulaWithLineBreakSurvivesEditing() async throws {
        let formula = PMNode(type: "mathInline", attrs: ["text": "a \\\\\nb"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p"], content: [
            PMNode(type: "text", text: "x "), formula, PMNode(type: "text", text: " y"),
        ])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)

        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await model.flush()

        #expect(engine.inserted.isEmpty)
        #expect(engine.saved.last?.children.contains(formula) == true)
    }

    /// The engine's event for the change can come before the cursor moves (it follows the read the cursor waits for,
    /// and the system pauses the engine at times): editing goes on meanwhile, although the item went. It ended there, and
    /// the keyboard hid and showed again (TypingUITests' test16 on a busy simulator).
    @Test(.timeLimit(.minutes(1))) func editingGoesOnWhileLeavingAList() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", nil)])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 1, 0]))
        model.activate(NodeRef(path: [0, 1, 0], node: line), node: line)
        var editsMeanwhile: Bool?
        engine.whileInserting = {
            engine.sendDocument(PMNode(type: "doc", content: [Self.list([("a", "Eins")]), PMNode(type: "paragraph", attrs: ["id": "n"])]))
            editsMeanwhile = model.active != nil
        }

        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { model.active?.ref == NodeRef(path: [1], id: "n") }

        #expect(editsMeanwhile == true, "Editing ended while the cursor moved")
        #expect(model.active?.ref == NodeRef(path: [1], id: "n"))
    }

    /// Return whose cursor finds no place (the new item isn't in the engine's document) ends editing once it's done, if
    /// a collaborator removed the block meanwhile, as a collaborator's removal does otherwise.
    @Test(.timeLimit(.minutes(1))) func returnWithoutAPlaceEndsEditingInARemovedBlock() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", "Zwei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        engine.enterResult = .moved(EngineCursor(path: [0, 1, 0], offset: 0))
        engine.whileInserting = {
            engine.whileInserting = nil
            engine.sendDocument(PMNode(type: "doc", content: [Self.list([("b", "Zwei")])]))
        }

        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { model.active == nil }

        #expect(model.active == nil)
    }

    /// Leaving a list that the engine refuses changes nothing and says so; the cursor stays in the item.
    @Test(.timeLimit(.minutes(1))) func refusedLiftSaysSo() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", nil), ("c", "Drei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 1, 0]))
        model.activate(NodeRef(path: [0, 1, 0], node: line), node: line)
        engine.enterResult = .refused

        model.activeText.append(AttributedString("\n"))
        model.activeTextChanged()
        while engine.enters.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await until { model.errorMessage != nil }

        #expect(model.errorMessage == String(localized: "The change could not be applied."))
        #expect(model.active?.ref.id == "b")
    }

    /// Backspace in a first item leaves the list, as the engine decides (Engine/tools/keys-check.ts): the cursor
    /// goes into the line it puts before the list, once the engine's document holds it.
    @Test(.timeLimit(.minutes(1))) func backspaceLeavingAListFocusesTheNewLine() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", nil), ("b", "Zwei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        engine.backspaceResult = .done(.leave, cursor: EngineCursor(path: [0], offset: 0))
        engine.whileInserting = {
            engine.document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "n"]), Self.list([("b", "Zwei")])])
        }

        #expect(model.backspaceAtStart())
        while model.active?.ref.id != "n" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.active?.ref == NodeRef(path: [0], id: "n"))
    }

    /// A first item with text leaves the list too, as on the web: the key goes to the engine with the text, where it
    /// used to end at a plan of "nothing".
    @Test(.timeLimit(.minutes(1))) func backspaceInAFirstItemWithTextGoesToTheEngine() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", "Zwei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 0, 0]))
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        engine.backspaceResult = .done(.leave, cursor: EngineCursor(path: [0], offset: 0))
        let typed = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins!")])
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [typed, Self.list([("b", "Zwei")])]) }

        // Input not yet saved goes with the key.
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        #expect(model.backspaceAtStart())
        while model.active?.ref.path != [0] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.backspaces.first?.node.plainText == "Eins!")
        #expect(model.active?.ref == NodeRef(path: [0], id: "a"))

        // The line stays the block being edited: its next save starts from what went with the key. From the block
        // before that input, the engine took the "!" for a collaborator's.
        engine.whileInserting = nil
        model.activeText.append(AttributedString("?"))
        model.activeTextChanged()
        await model.flush()
        #expect(engine.saved.last?.plainText == "Eins!?")
        #expect(engine.bases.last??.plainText == "Eins!")
    }

    /// Backspace in an empty code block goes to the engine, which turns it into a paragraph, as on the web
    /// (Engine/tools/keys-check.ts): the cursor goes into the paragraph. Backspace had no way to get rid of a code block.
    /// The document with the paragraph can come before the key's answer: editing goes on meanwhile. A code block that
    /// turned into another block used to end it (`followMovedBlocks`), and the keyboard hid until the paragraph had the
    /// cursor.
    @Test(.timeLimit(.minutes(1))) func backspaceInAnEmptyCodeBlockMakesItAParagraph() async throws {
        let code = PMNode(type: "codeBlock")
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [code]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: code), node: code)
        engine.backspaceResult = .done(.plain, cursor: EngineCursor(path: [0], offset: 0))
        var editingEnded = false
        engine.whileInserting = {
            engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "n"])]))
            editingEnded = !model.hasActiveBlock
        }

        #expect(model.backspaceAtStart())
        while model.active?.type != "paragraph" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!editingEnded, "Editing ended between the code block and the paragraph")
        #expect(engine.backspaces.first?.node.type == "codeBlock")
        #expect(engine.backspaces.first?.node.children.isEmpty == true)
        #expect(model.active?.ref == NodeRef(path: [0], id: "n"))
    }

    /// The bar's trash goes by what the editor shows, before it is saved: an empty line that is all a column holds stands
    /// for the columns, one with a letter for itself.
    @Test func theTrashGoesByWhatWasTyped() throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let columns = PMNode(type: "columns", content: [PMNode(type: "column", content: [line]), PMNode(type: "column", content: [PMNode(type: "paragraph")])])
        let model = try Self.model(FakeDocumentEngine(document: PMNode(type: "doc", content: [columns])))
        #expect(model.trashTarget == nil)
        model.activate(NodeRef(path: [0, 0, 0], node: line), node: line)
        #expect(model.trashTarget == NodeRef(path: [0], node: columns))
        #expect(model.trashTarget?.type == "columns")
        model.activeText.append(AttributedString("x"))
        model.activeTextChanged()
        #expect(model.trashTarget == NodeRef(path: [0, 0, 0], id: "a"))
    }

    /// The trash deletes the block its question named, also after a collaborator's line above moved it: the engine finds
    /// columns by the line in them. No other kind of block: with their line beside it, only the line itself would go.
    @Test func theTrashDeletesWhatItsQuestionNamed() async throws {
        func line(_ id: String, _ text: String? = nil) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })
        }
        func columns(_ first: PMNode...) -> PMNode {
            PMNode(type: "columns", content: [PMNode(type: "column", content: first), PMNode(type: "column", content: [line("b")])])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [columns(line("a"))]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0, 0], node: line("a")), node: line("a"))
        let asked = model.trashTarget?.type
        engine.sendDocument(PMNode(type: "doc", content: [line("n", "Neu"), columns(line("a"), line("c", "Dazu"))]))
        await model.trash(asked)
        #expect(engine.deleted.isEmpty)

        engine.sendDocument(PMNode(type: "doc", content: [line("n", "Neu"), columns(line("a"))]))
        await model.trash(asked)
        #expect(engine.deleted == [.id("a")])
        #expect(engine.deletedAround == ["columns"])
        #expect(model.active == nil)
    }

    /// A line on its own goes by its id, also when it moved while the question showed, and what was typed goes in first,
    /// so that Undo brings it back. Its type was lost with the move, and the trash did nothing.
    @Test func theTrashDeletesALineThatMoved() async throws {
        func line(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("a", "Eins"), line("b", "Zwei")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("a", "Eins")), node: line("a", "Eins"))
        let asked = model.trashTarget?.type
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        engine.sendDocument(PMNode(type: "doc", content: [line("n", "Neu"), line("a", "Eins"), line("b", "Zwei")]))
        #expect(model.active?.ref.path == [1])
        await model.trash(asked)
        #expect(engine.saved.last?.plainText == "Eins!")
        #expect(engine.deleted == [.id("a")])
        #expect(engine.deletedAround == [nil])
        #expect(engine.lifecycle.last == "delete after 1", "The line went before its last letter was saved")
        #expect(model.active == nil)
    }

    /// With no engine to take the deletion (its web process ended), the line stays with what was typed, which goes in once
    /// the engine is back.
    @Test func theTrashKeepsInputWithoutAnEngine() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "callout", content: [line])]))
        engine.savesUnavailable = true
        engine.deletionResult = .unavailable
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0, 0], node: line), node: line)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        await model.trash("callout")
        #expect(engine.deletedAround == ["callout"])
        #expect(String(model.activeText.characters) == "Eins!")
        #expect(model.session.overrides["a"]?.plainText == "Eins!", "The input is gone, and the line isn't")
    }

    /// A tap into another line while the trash still saves the first: neither goes. The other one went, being a paragraph too.
    @Test(.timeLimit(.minutes(1))) func theTrashLeavesALineTappedMeanwhile() async throws {
        func line(_ id: String, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
        }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("a", "Eins"), line("b", "Zwei")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line("a", "Eins")), node: line("a", "Eins"))
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        engine.holdsNextSave = true
        let trash = Task { await model.trash("paragraph") }
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        model.activate(NodeRef(path: [1], node: line("b", "Zwei")), node: line("b", "Zwei"))
        engine.heldSave?.resume()
        await trash.value
        #expect(engine.deleted.isEmpty)
        #expect(model.active?.ref.id == "b")
    }

    /// Backspace in an empty line after a divider marks the divider first, as the web selects it, and the line stays with
    /// the keyboard: nothing goes to the engine. The next Backspace names it, the engine removes it, and the line, moved up
    /// into its place, stays the block being edited (Engine/tools/keys-check.ts).
    @Test(.timeLimit(.minutes(1))) func backspaceAfterADividerMarksItFirst() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "b"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "horizontalRule"), line]))
        let model = try Self.model(engine)
        engine.plans = BackspacePlans(empty: .select([0]), text: .removeBefore([0]))
        model.activate(NodeRef(path: [1], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(model.backspaceAtStart())
        while model.markedBlockPath == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.markedBlockPath == [0])
        #expect(engine.backspaces.isEmpty)

        engine.backspaceResult = .done(.removeBefore([0]), cursor: EngineCursor(path: [0], offset: 0))
        engine.whileInserting = { engine.document = PMNode(type: "doc", content: [line]) }
        #expect(model.backspaceAtStart())
        while model.active?.ref.path != [0] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.backspaceMarks == [[0]])
        #expect(model.markedBlockPath == nil)
        #expect(model.active?.ref == NodeRef(path: [0], id: "b"))
    }

    /// Typing takes the mark away: the next Backspace after the text has nothing marked to remove.
    @Test(.timeLimit(.minutes(1))) func typingUnmarksTheBlockBefore() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "b"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "horizontalRule"), line]))
        let model = try Self.model(engine)
        engine.plans = BackspacePlans(empty: .select([0]), text: .removeBefore([0]))
        model.activate(NodeRef(path: [1], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.backspaceAtStart())
        while model.markedBlockPath == nil { try await Task.sleep(for: .milliseconds(10)) }

        model.activeText.append(AttributedString("x"))
        model.activeTextChanged()

        #expect(model.markedBlockPath == nil)
    }

    /// A collaborator's block in place of the marked one takes the mark away: the next Backspace marks anew instead of
    /// removing a block the user never marked.
    @Test(.timeLimit(.minutes(1))) func aBlockInPlaceOfTheMarkedOneUnmarks() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "b"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "horizontalRule"), line]))
        let model = try Self.model(engine)
        engine.plans = BackspacePlans(empty: .select([0]), text: .removeBefore([0]))
        model.activate(NodeRef(path: [1], node: line), node: line)
        while model.answers?.backspace == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.backspaceAtStart())
        while model.markedBlockPath == nil { try await Task.sleep(for: .milliseconds(10)) }

        engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "image", attrs: ["src": "/a.png"]), line]))

        #expect(await until { model.markedBlockPath == nil })
    }

    /// A tap on an image selects it, as the web's editor does: editing ends, so the keyboard goes, and the image is
    /// marked for its menu. A change from its menu keeps it marked; another image in its place takes the mark away.
    @Test(.timeLimit(.minutes(1))) func aTappedImageStaysSelectedThroughItsMenu() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        func image(_ src: String, align: String) -> PMNode { PMNode(type: "image", attrs: ["src": .string(src), "align": .string(align)]) }
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line, image("/api/files/1/a.png", align: "center")]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)

        model.selectBlock([1])

        #expect(!model.hasActiveBlock)
        #expect(model.markedBlockPath == [1])
        await model.setAttributes(of: NodeRef(path: [1], node: image("/api/files/1/a.png", align: "center")), ["align": "left"])
        engine.sendDocument(PMNode(type: "doc", content: [line, image("/api/files/1/a.png", align: "left")]))
        #expect(await until { model.document.children.last?.string("align") == "left" })
        #expect(model.markedBlockPath == [1])
        // A second change while the document still shows the first, or one the engine refused: still selected.
        await model.setAttributes(of: NodeRef(path: [1], node: image("/api/files/1/a.png", align: "left")), ["align": "right", "alt": "Neu"])
        let typed = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "x")])
        engine.sendDocument(PMNode(type: "doc", content: [typed, image("/api/files/1/a.png", align: "left")]))
        #expect(await until { !model.document.children[0].children.isEmpty })
        #expect(model.markedBlockPath == [1])

        engine.sendDocument(PMNode(type: "doc", content: [typed, image("/api/files/2/b.png", align: "left")]))
        #expect(await until { model.markedBlockPath == nil })
    }

    /// "Replace" in an image's menu puts the uploaded photo's file in the image, found where it moved when a block came
    /// in above it during the upload, and by its file when a collaborator changed it meanwhile. The image keeps its
    /// place, alignment and link; the old picture's alt text, height and aspect ratio go. An image gone meanwhile changes
    /// nothing.
    @Test(.timeLimit(.minutes(1))) func replacingAnImageFindsItWhereItMoved() async throws {
        let image = PMNode(type: "image", attrs: ["src": "/api/files/1/a.png", "align": "left", "alt": "Old", "href": "https://example.com"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [image]))
        let model = try Self.model(engine)
        let upload = Attachment(id: "2", fileName: "b.png", fileSize: 7, mimeType: "image/png")

        model.requestImageReplacement(of: NodeRef(path: [0], node: image))
        #expect(model.pendingMedia?.replacing == ImageReplacement(path: [0], image: image))
        let target = model.takeMediaTarget()
        engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "n"]), image]))
        #expect(await until { model.document.children.count == 2 })

        #expect(await model.insertUploads([upload], to: target) == .applied)
        #expect(engine.attributeTargets == [.path([1], type: "image")])
        #expect(engine.attributeValues == [["src": "/api/files/2/b.png", "attachmentId": "2", "size": 7, "alt": .null, "height": .null, "aspectRatio": .null]])
        #expect(engine.inserted.isEmpty)

        let described = PMNode(type: "image", attrs: ["src": "/api/files/1/a.png", "align": "left", "alt": "Neu", "href": "https://example.com"])
        engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "n"]), described]))
        #expect(await until { model.document.children.last?.string("alt") == "Neu" })
        #expect(await model.insertUploads([upload], to: target) == .applied)
        #expect(engine.attributeTargets == [.path([1], type: "image"), .path([1], type: "image")])

        engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "n"])]))
        #expect(await until { model.document.children.count == 1 })
        #expect(await model.insertUploads([upload], to: target) == .refused)
        #expect(engine.attributeValues.count == 2)
    }

    /// Of two copies of an image (Duplicate), the one at its place takes the photo. Where neither is there unchanged,
    /// none does: the file doesn't tell which.
    @Test(.timeLimit(.minutes(1))) func replacingADuplicatedImageTakesTheOneAtItsPlace() async throws {
        let image = PMNode(type: "image", attrs: ["src": "/api/files/1/a.png", "align": "center"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [image, image]))
        let model = try Self.model(engine)
        let upload = Attachment(id: "2", fileName: "b.png", fileSize: 7, mimeType: "image/png")

        model.requestImageReplacement(of: NodeRef(path: [1], node: image))
        #expect(await model.insertUploads([upload], to: model.takeMediaTarget()) == .applied)
        #expect(engine.attributeTargets == [.path([1], type: "image")])

        model.requestImageReplacement(of: NodeRef(path: [1], node: image))
        let target = model.takeMediaTarget()
        let left = PMNode(type: "image", attrs: ["src": "/api/files/1/a.png", "align": "left"])
        engine.sendDocument(PMNode(type: "doc", content: [left, left]))
        #expect(await until { model.document.children.first?.string("align") == "left" })
        #expect(await model.insertUploads([upload], to: target) == .refused)
        #expect(engine.attributeTargets.count == 1)
    }

    /// Alt text is saved as the web saves it: without backslashes, brackets and exclamation marks, every run of spaces
    /// and line breaks one space, trimmed; nothing left takes the alt text away.
    @Test func altTextIsCleanedAsOnTheWeb() {
        #expect(BlockMenu.cleanAltText("  Ein\n\n[Bild]   mit\tLicht!  ") == "Ein Bild mit Licht")
        #expect(BlockMenu.cleanAltText(#"a\b"#) == "ab")
        #expect(BlockMenu.cleanAltText(" ! [] \n ") == nil)
    }

    /// A PDF becomes an attachment, and an attachment a PDF or an audio block, as the web's menus make them: with the
    /// block's file, name, size and attachment, from the block as the engine holds it. Nothing else converts.
    @Test func filesConvertAsOnTheWeb() async throws {
        let pdf = PMNode(type: "pdf", attrs: ["src": "/api/files/a1/Plan.pdf", "name": "Plan.pdf", "size": 1200,
                                              "attachmentId": "a1", "width": 800, "height": 600, "placeholder": .null])
        let attachment = PMNode(type: "attachment", attrs: ["url": "/api/files/a2/Ton.mp3", "name": "Ton.mp3", "mime": "audio/mpeg",
                                                            "size": .null, "attachmentId": "a2"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [pdf, attachment]))
        let model = try Self.model(engine)

        await model.convertFile(NodeRef(path: [0], node: pdf), to: "attachment")
        #expect(engine.replacedWith.last == [PMNode(type: "attachment", attrs: [
            "url": "/api/files/a1/Plan.pdf", "name": "Plan.pdf", "size": 1200, "attachmentId": "a1", "mime": "application/pdf",
        ])])
        #expect(engine.expectations.last == pdf)
        await model.convertFile(NodeRef(path: [1], node: attachment), to: "audio")
        #expect(engine.replacedWith.last == [PMNode(type: "audio", attrs: ["src": "/api/files/a2/Ton.mp3", "name": "Ton.mp3", "attachmentId": "a2"])])
        #expect(NodeFactory.fileBlock("pdf", from: attachment)?.attrs?["src"] == "/api/files/a2/Ton.mp3")

        #expect(NodeFactory.fileBlock("audio", from: pdf) == nil)
        #expect(NodeFactory.fileBlock("image", from: attachment) == nil)
        #expect(NodeFactory.fileBlock("pdf", from: PMNode(type: "attachment", attrs: ["url": "", "name": "Leer.pdf"])) == nil)
        await model.convertFile(NodeRef(path: [0], node: pdf), to: "audio")
        #expect(engine.replacedWith.count == 2)
        #expect(model.errorMessage != nil)
    }

    /// The web embeds an attachment as a PDF or as audio by its type: its MIME type, else its name's extension, also
    /// where the MIME type is a generic one.
    @Test func attachmentsEmbedByTheirType() {
        func attachment(_ name: String, mime: String? = nil) -> PMNode {
            PMNode(type: "attachment", attrs: ["url": .string("/api/files/a/\(name)"), "name": .string(name), "mime": mime.map { .string($0) } ?? .null])
        }
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Plan.pdf", mime: "application/pdf")) == "pdf")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Ton.mp3", mime: "audio/mpeg")) == "audio")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Ton.m4a")) == "audio")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Scan.pdf")) == "pdf")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Scan.pdf", mime: "application/octet-stream")) == "pdf")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Ton", mime: "audio/x-m4a")) == "audio")
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Film.mp4", mime: "video/mp4")) == nil)
        #expect(NodeFactory.embeddedType(ofAttachment: attachment("Notizen.txt")) == nil)
    }

    /// A list's items are elements of their own, as the web's handle takes each item: "Arrange Blocks" lists them one
    /// by one, and a move names the item, not its list (the engine moves it, Engine/tools/steps-check.ts).
    @Test(.timeLimit(.minutes(1))) func listItemsAreElementsOfTheirOwn() async throws {
        func line(_ id: String, _ text: String) -> PMNode { PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)]) }
        let tasks = PMNode(type: "taskList", content: ["a", "b"].map { PMNode(type: "taskItem", attrs: ["checked": .bool(false)], content: [line($0, $0)]) })
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line("v", "Vor"), tasks, Self.list([("x", "X"), ("y", "Y")])]))
        let model = try Self.model(engine)

        #expect(model.elements.map(\.node.type) == ["paragraph", "taskItem", "taskItem", "listItem", "listItem"])
        #expect(model.elements.map(\.ref.path) == [[0], [1, 0], [1, 1], [2, 0], [2, 1]])
        // The second checklist item to the top, as the arrange sheet reports it; then the first by drag below the bullet
        // list's last item, and a bullet item above the paragraph.
        await model.moveBlocks(from: IndexSet(integer: 2), to: 0)
        await model.moveBlock(identity: model.elements[1].ref.identity, relativeTo: model.elements[4].ref, before: false)
        await model.moveBlock(identity: model.elements[3].ref.identity, relativeTo: model.elements[0].ref, before: true)
        #expect(engine.moved.map(\.target) == [.path([1, 1], type: "taskItem"), .path([1, 0], type: "taskItem"), .path([2, 0], type: "listItem")])
        #expect(engine.moved.map(\.destination) == [.id("v", path: [0]), .path([2, 1], type: "listItem"), .id("v", path: [0])])
        #expect(engine.moved.map(\.position) == [.before, .after, .before])
    }

    /// Indenting a list item goes to the engine with the line's input saved first, and the line stays the block being
    /// edited at its new place: it keeps its id, and the page follows it (`followMovedBlocks`), so the keyboard and the
    /// text stay. The toolbar offers the step only in a list item.
    @Test(.timeLimit(.minutes(1))) func indentingAnItemKeepsEditingItsLine() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", "Zwei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 1, 0]))
        model.activate(NodeRef(path: [0, 1, 0], node: line), node: line)
        #expect(model.isInListItem)
        model.activeText.append(AttributedString("!"))
        model.activeTextChanged()
        let typed = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Zwei!")])
        let first = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let nested = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [typed])])
        engine.whileInserting = {
            // The save of the input comes first; the move then nests the item.
            guard !engine.itemLevelMoves.isEmpty else { return }
            engine.document = PMNode(type: "doc", content: [PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [first, nested])])])
        }

        await model.moveActiveItemLevel(inward: true)
        #expect(engine.saved.last?.plainText == "Zwei!")
        #expect(engine.itemLevelMoves.map(\.target) == [.id("b", path: [0, 1, 0])])
        #expect(engine.itemLevelMoves.map(\.inward) == [true])
        #expect(model.active?.ref == NodeRef(path: [0, 0, 1, 0, 0], id: "b"))
        #expect(String(model.activeText.characters) == "Zwei!")
        #expect(model.isInListItem)

        // Outside a list item there is nothing to move.
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "p"], content: [PMNode(type: "text", text: "Text")])
        engine.sendDocument(PMNode(type: "doc", content: [paragraph]))
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        #expect(!model.isInListItem)
        await model.moveActiveItemLevel(inward: true)
        #expect(engine.itemLevelMoves.count == 1)
    }

    /// A Markdown mark typed at a paragraph's start turns the line into its block, as the web's input rules do: the mark
    /// goes, the engine turns the line, and the line stays the block being edited (it keeps its id), so what is typed
    /// next lands in it. A heading takes the line's type along, and so does a code block, which has no id: the line is
    /// where the engine puts the cursor. Deleting text down to a mark turns nothing.
    @Test(.timeLimit(.minutes(1)), arguments: [("- ", "bulletList"), ("# ", "heading1"), ("``` ", "codeBlock")])
    func markdownMarkTurnsTheLineWhileItIsEdited(mark: String, kind: String) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        func type(_ text: String) {
            model.activeText.append(AttributedString(text))
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
            model.activeTextChanged()
        }
        let turned = switch kind {
        case "bulletList": Self.list([("a", nil)])
        case "codeBlock": PMNode(type: "codeBlock")
        default: PMNode(type: "heading", attrs: ["id": "a", "level": 1])
        }
        let path = kind == "bulletList" ? [0, 0, 0] : [0]
        let turnedType = ["bulletList": "paragraph", "heading1": "heading", "codeBlock": "codeBlock"][kind]
        engine.convertResult = .moved(EngineCursor(path: path, offset: 0))
        engine.whileInserting = {
            // A letter typed while the engine saves the line, and one while it turns it.
            type(engine.converted.isEmpty ? "M" : "d")
            guard !engine.converted.isEmpty else { return }
            engine.document = PMNode(type: "doc", content: [turned])
        }

        for character in mark { type(String(character)) }
        while engine.converted.isEmpty || model.active?.ref.path != path || model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.converted.map(\.kind) == [kind])
        #expect(engine.saved.first?.plainText == "")
        #expect(model.active?.ref == NodeRef(path: path, id: kind == "codeBlock" ? nil : "a"))
        #expect(model.active?.type == turnedType)
        #expect(String(model.activeText.characters) == "Md", "letters typed while the line turned were lost")
        // The engine's document comes once more as an event: what was typed since isn't in it yet, and stays.
        engine.whileInserting = nil
        engine.sendDocument()
        #expect(String(model.activeText.characters) == "Md", "the document event took the typed letters")

        // Typing goes on in the same line, saved as what it is now.
        type("x")
        await model.flush()
        #expect(engine.saved.last?.plainText == "Mdx")
        #expect(engine.saved.last?.type == turnedType)
        // It starts from the line as the engine turned it, empty: from the line with "Md" in it, the engine took those
        // letters for deleted by someone else.
        #expect(engine.bases.last??.plainText == "")
        #expect(engine.bases.last??.type == turnedType)

        // Deleting the "x" of "- x" leaves "- " behind: nothing was typed, nothing turns.
        let dashed = PMNode(type: "paragraph", attrs: ["id": "d"], content: [PMNode(type: "text", text: "- x")])
        engine.sendDocument(PMNode(type: "doc", content: [dashed]))
        model.activate(NodeRef(path: [0], node: dashed), node: dashed)
        model.activeText.removeSubrange(model.activeText.characters.index(before: model.activeText.endIndex)..<model.activeText.endIndex)
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.converted.count == 1)
        #expect(String(model.activeText.characters) == "- ")
    }

    /// A mark and the letter after it in one change, as the text view reports keys that come faster than the page takes
    /// them (XCUITest's): the line turns all the same, and the letter stays in it with the caret after it. The mark stayed
    /// as text before ("- Mdliste…" in test94).
    @Test(.timeLimit(.minutes(1)), arguments: ["- M", "``` M"])
    func markWithTheNextLetterInOneChangeTurnsTheLine(typed: String) async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        let code = typed.hasPrefix("```")
        engine.convertResult = .moved(EngineCursor(path: code ? [0] : [0, 0, 0], offset: 1))
        engine.whileInserting = {
            guard !engine.converted.isEmpty else { return }
            engine.document = PMNode(type: "doc", content: [
                code ? PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "M")]) : Self.list([("a", "M")]),
            ])
        }

        model.activeText.append(AttributedString(typed))
        model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
        model.activeTextChanged()
        await until { !engine.converted.isEmpty }
        try #require(!engine.converted.isEmpty, "the mark stays in the line")
        #expect(String(model.activeText.characters) == "M", "the letter went")
        guard case .insertionPoint(let caret) = model.activeSelection.indices(in: model.activeText) else {
            Issue.record("no caret")
            return
        }
        #expect(caret == model.activeText.endIndex, "the caret isn't after the letter")
        while model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.converted.map(\.kind) == [code ? "codeBlock" : "bulletList"])
        #expect(engine.saved.first?.plainText == "M")
        #expect(model.active?.ref.path == (code ? [0] : [0, 0, 0]))
        #expect(String(model.activeText.characters) == "M")
    }

    /// A mark the engine doesn't turn the line for comes back: the line is what was typed, and it isn't taken for a
    /// mark a second time.
    @Test(.timeLimit(.minutes(1))) func refusedMarkComesBack() async throws {
        let line = PMNode(type: "paragraph", attrs: ["id": "a"])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: line), node: line)
        engine.convertResult = .refused
        for character in "- " {
            model.activeText.append(AttributedString(String(character)))
            model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.endIndex)
            model.activeTextChanged()
        }
        while engine.converted.isEmpty || model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(10)) }
        #expect(String(model.activeText.characters) == "- ")
        // The editor reports the text the app set, as SwiftUI does.
        model.activeTextChanged()
        try await Task.sleep(for: .milliseconds(50))
        #expect(engine.converted.count == 1)
        #expect(model.errorMessage == String(localized: "The change could not be applied."))
        await model.flush()
        #expect(engine.saved.last?.plainText == "- ")
    }

    /// "Duplicate" in a list item copies the item: its first line copied alone became a second line of the same item.
    /// Another line of the item is copied as that line.
    @Test(.timeLimit(.minutes(1))) func duplicateInAnItemCopiesTheItem() async throws {
        func line(_ id: String, _ text: String) -> PMNode { PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)]) }
        let item = PMNode(type: "taskItem", attrs: ["checked": .bool(true)], content: [line("a", "Eins"), line("b", "Zwei")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "taskList", content: [item])]))
        let model = try Self.model(engine)

        await model.duplicate(NodeRef(path: [0, 0, 0], node: item.children[0]))
        await model.duplicate(NodeRef(path: [0, 0, 1], node: item.children[1]))
        #expect(engine.inserted.map(\.node.type) == ["taskItem", "paragraph"])
        #expect(engine.inserted.first?.node.plainText == "EinsZwei")
        #expect(engine.inserted.first?.node.bool("checked") == true)
        #expect(engine.inserted.map(\.target) == [.path([0, 0], type: "taskItem"), .id("b", path: [0, 0, 1])])
    }

    /// In a code block with code, Backspace at its start stays the text view's, which has nothing to delete there.
    @Test func backspaceInACodeBlockWithCodeStaysTheTextViews() throws {
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let x = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [code]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: code), node: code)

        #expect(!model.backspaceAtStart())
        #expect(engine.backspaces.isEmpty)
    }

    /// "/Heading" in an item's only line goes to the engine as a conversion, which takes the line out of the list as the
    /// heading, as on the web (Engine/tools/conversions-check.ts); the cursor goes to its end.
    @Test(.timeLimit(.minutes(1))) func headingTakesLineOutOfList() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [Self.list([("a", "Eins"), ("b", "Zwei")])]))
        let model = try Self.model(engine)
        let line = try #require(model.node(at: [0, 1, 0]))
        model.activate(NodeRef(path: [0, 1, 0], node: line), node: line)
        engine.convertResult = .moved(EngineCursor(path: [1], offset: 4))
        engine.whileInserting = {
            engine.document = PMNode(type: "doc", content: [
                Self.list([("a", "Eins")]),
                PMNode(type: "heading", attrs: ["id": "h", "level": 2], content: [PMNode(type: "text", text: "Zwei")]),
            ])
        }

        model.convertActive(to: .heading2)
        while model.active?.ref.id != "h" { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.converted.first?.target == .id("b") && engine.converted.first?.kind == "heading2")
        #expect(model.active?.ref == NodeRef(path: [1], id: "h"))
        #expect(model.cursorRequest == .end)
    }

    /// A bullet list of single-paragraph items (id, text).
    private static func list(_ items: [(String, String?)]) -> PMNode {
        PMNode(type: "bulletList", content: items.map { id, text in
            PMNode(type: "listItem", content: [PMNode(type: "paragraph", attrs: ["id": .string(id)], content: text.map { [PMNode(type: "text", text: $0)] })])
        })
    }

    /// Its web process ends, as iOS ends it while another app is in front: it holds and takes nothing until it is back.
    private static func end(_ engine: FakeDocumentEngine) {
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        engine.onTerminated?()
    }

    /// The page opens it again by itself, and it sends its first document.
    private static func reopen(_ engine: FakeDocumentEngine, with document: PMNode) async {
        await until { !engine.opened.isEmpty }
        engine.savesUnavailable = false
        engine.status = .synced
        engine.sendDocument(document)
    }

    private static func model(_ engine: FakeDocumentEngine) throws -> DocumentModel {
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        return model
    }

    /// Where the active text's cursor is, or where its selection starts and ends, in characters.
    private static func selected(_ model: DocumentModel) -> [Int] {
        let text = model.activeText
        func offset(_ index: AttributedString.Index) -> Int { text.characters.distance(from: text.startIndex, to: index) }
        switch model.activeSelection.indices(in: text) {
        case .insertionPoint(let cursor): return [offset(cursor)]
        case .ranges(let ranges): return ranges.ranges.flatMap { [offset($0.lowerBound), offset($0.upperBound)] }
        }
    }

    /// Input still waiting for its save goes in before an embed is unsynced: saved after it, a block without an id (code,
    /// a toggle's title) was looked for where the embed's blocks had pushed something else, and the input was lost.
    @Test func unsyncSavesTheInputFirst() async throws {
        let reference = PMNode(type: "transclusionReference", attrs: ["sourcePageId": "s", "transclusionId": "t"])
        let code = PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "let a = 1")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [reference, code]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [1], node: code), node: code)
        model.activeCode = "let a = 10"
        model.activeCodeChanged()
        var savedBefore: [String]?
        engine.whileInserting = { if !engine.replacedReferences.isEmpty { savedBefore = engine.saved.map(\.plainText) } }

        await model.unsyncReference(reference, at: NodeRef(path: [0], node: reference), content: [PMNode(type: "paragraph"), PMNode(type: "paragraph")])
        #expect(savedBefore == ["let a = 10"])
    }

    /// Unsync of a synced block embedded from another page: once the server answers, the engine finds the embed where it
    /// is by then (Engine/tools/conversions-check.ts), from where the page showed it and its source. A second tap's late
    /// answer, with the embed gone from the page, sends nothing.
    @Test func unsyncSendsTheEmbedsSource() async throws {
        let reference = PMNode(type: "transclusionReference", attrs: ["sourcePageId": "s", "transclusionId": "t"])
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph, reference]))
        let model = try Self.model(engine)
        let ref = NodeRef(path: [1], node: reference)
        let content = [PMNode(type: "paragraph", attrs: ["id": "c"], content: [PMNode(type: "text", text: "Inhalt")])]

        await model.unsyncReference(reference, at: ref, content: content)
        engine.document = PMNode(type: "doc", content: [paragraph] + content)
        engine.sendDocument()
        await model.unsyncReference(reference, at: ref, content: content)

        #expect(engine.replacedReferences.count == 1)
        let replaced = try #require(engine.replacedReferences.first)
        #expect(replaced.path == [1] && replaced.sourcePageId == "s" && replaced.transclusionId == "t" && replaced.nodes == content)
    }

    /// The column count goes to the engine as one command (Engine/tools/conversions-check.ts), the input typed in the
    /// columns first; editing in a column that merges into another ends. A synced block's source unsyncs the same way.
    @Test(.timeLimit(.minutes(1))) func columnsAndUnsyncGoToTheEngine() async throws {
        let lines = ["Links", "Mitte", "Rechts"].enumerated().map { index, text in
            PMNode(type: "paragraph", attrs: ["id": .string("l\(index)")], content: [PMNode(type: "text", text: text)])
        }
        let columns = PMNode(type: "columns", attrs: ["layout": "three_equal"], content: lines.map { PMNode(type: "column", content: [$0]) })
        let synced = PMNode(type: "paragraph", attrs: ["id": "q"], content: [PMNode(type: "text", text: "Quelle")])
        let source = PMNode(type: "transclusionSource", attrs: ["id": "s"], content: [synced])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [columns, source]))
        let model = try Self.model(engine)
        func typing(at path: [Int], _ line: PMNode) {
            model.activate(NodeRef(path: path, node: line), node: line)
            model.activeText.append(AttributedString("!"))
            model.activeTextChanged()
        }

        typing(at: [0, 0, 0], lines[0])
        await model.setColumnCount(4, at: [0])
        #expect(engine.saved.map(\.plainText) == ["Links!"])
        #expect(engine.columnCounts.first?.target == .path([0], type: "columns") && engine.columnCounts.first?.count == 4)
        #expect(model.active?.ref.id == "l0")

        typing(at: [0, 2, 0], lines[2])
        await model.setColumnCount(2, at: [0])
        #expect(engine.saved.last?.plainText == "Rechts!")
        #expect(engine.columnCounts.last?.count == 2)
        #expect(model.active == nil)

        typing(at: [1, 0], synced)
        await model.unsyncSource(NodeRef(path: [1], node: source))
        #expect(engine.saved.last?.plainText == "Quelle!")
        #expect(engine.unsynced == [.id("s")])
    }

    /// An error in the engine once loaded: it closes, keeping what the server hadn't confirmed, and opens again, and the
    /// input it hadn't saved goes in when it is back. The error used to be only logged.
    @Test(.timeLimit(.minutes(1))) func engineErrorOpensTheEngineAgainWithTheInput() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let document = PMNode(type: "doc", content: [paragraph])
        let engine = FakeDocumentEngine(document: document)
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()

        // As the web engine does: it closes, then reports it, and takes nothing meanwhile.
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        engine.onFailure?(.engineError)
        #expect(model.active == nil)
        #expect(!model.isEditable)
        while engine.saved.isEmpty || engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.savesUnavailable = false
        engine.document = document
        engine.sendDocument()

        #expect(engine.opened == ["p"])
        #expect(model.isEditable)
        while engine.saved.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(engine.saved.map(\.plainText) == ["Eins neu", "Eins neu"])
    }

    /// A second engine error on the page leaves it read-only with a message; the engine opens again only on a refresh.
    @Test(.timeLimit(.minutes(1))) func secondEngineErrorLeavesThePageReadOnly() async throws {
        let document = PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])])
        let engine = FakeDocumentEngine(document: document)
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        engine.status = .idle
        engine.document = nil
        engine.onFailure?(.engineError)
        while engine.opened.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        engine.document = document
        engine.sendDocument()
        #expect(model.isEditable)

        engine.status = .idle
        engine.document = nil
        engine.onFailure?(.engineError)
        try await Task.sleep(for: .milliseconds(100))
        #expect(engine.opened == ["p"])
        #expect(!model.isEditable)
        #expect(model.errorMessage == String(localized: "The editor stopped after an error. The page is read-only; pull down to try again."))
    }

    /// A document event that arrives after the page left keeps it read-only, as does the closing engine's last document:
    /// each made the page count as live again, editable while its engine closed.
    @Test(.timeLimit(.minutes(1))) func documentAfterLeavingKeepsThePageReadOnly() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        let closing = model.suspend()
        engine.sendDocument()  // an event still on its way
        #expect(!model.isEditable)
        await closing.value
        engine.sendDocument()  // the closing engine's last document
        #expect(!model.isEditable)
    }

    /// Leaving the page while its engine opens: a document the opening engine sends before the close that follows keeps
    /// the page read-only.
    @Test(.timeLimit(.minutes(1))) func documentFromAnOpenBeforeItsCloseKeepsThePageReadOnly() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.status = .idle
        var editableWhileOpening: Bool?
        engine.whileOpening = {
            engine.sendDocument()
            editableWhileOpening = model.isEditable
        }

        model.resume()
        await model.suspend().value

        #expect(engine.lifecycle == ["open", "close"])
        #expect(editableWhileOpening == false)
        #expect(!model.isEditable)
    }

    /// A save refused after the page left, for the block it edited, keeps the page read-only, also when the refusal
    /// arrives once the engine is closed: showing the engine's block again counted the page as live, editable with its
    /// engine closed.
    @Test(.timeLimit(.minutes(1))) func refusedSaveAfterLeavingKeepsThePageReadOnly() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Eins")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeText.append(AttributedString(" neu"))
        model.activeTextChanged()
        engine.refusesSaves = true
        engine.holdsNextSave = true

        await model.suspend().value
        while engine.heldSave == nil { try await Task.sleep(for: .milliseconds(10)) }
        engine.heldSave?.resume()
        while model.errorMessage == nil { try await Task.sleep(for: .milliseconds(10)) }

        #expect(engine.lifecycle == ["close"])
        #expect(!model.isEditable)
    }

    /// A link and a line break added in the app come back from the engine with the attributes its schema fills in (the
    /// link's `rel`, `class` and `title`, the break's direction): no collaborator's change, so the editor keeps its text as
    /// it is. Inline content compares as the editor shows it.
    @Test(.timeLimit(.minutes(1))) func engineFilledAttributesAreNoCollaboratorsChange() async throws {
        let paragraph = PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Docmost")])
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [paragraph]))
        let model = try Self.model(engine)
        model.activate(NodeRef(path: [0], node: paragraph), node: paragraph)
        model.activeText.link = URL(string: "https://docmost.com")
        model.activeText.append(AttributedString(String(InlineAttributedText.lineBreak) + "Wiki"))
        model.activeTextChanged()
        await model.flush()
        let link = PMMark(type: "link", attrs: ["href": "https://docmost.com", "target": "_blank", "internal": false])
        #expect(engine.saved.last?.children == [
            PMNode(type: "text", marks: [link], text: "Docmost"), PMNode(type: "hardBreak"), PMNode(type: "text", text: "Wiki"),
        ])
        let edited = model.activeText

        let filled = PMMark(type: "link", attrs: ["href": "https://docmost.com", "target": "_blank", "rel": "noopener noreferrer nofollow",
                                                  "class": .null, "title": .null, "internal": false])
        engine.sendDocument(PMNode(type: "doc", content: [
            PMNode(type: "paragraph", attrs: ["id": "a"], content: [
                PMNode(type: "text", marks: [filled], text: "Docmost"), PMNode(type: "hardBreak", attrs: ["dir": "auto"]),
                PMNode(type: "text", text: "Wiki"),
            ]),
        ]))
        try await Task.sleep(for: .milliseconds(200))

        #expect(model.activeText == edited)
    }

    /// An upload's error goes to the whole app, where it shows also once the page has closed: it went to the page's toast,
    /// which closed with it. Changes that wait for the page don't take its place: the app shows one notice at a time.
    @Test(.timeLimit(.minutes(1))) func uploadErrorIsToldAppWide() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        engine.unconfirmedChanges = 1
        var notices: [String] = []
        model.dependencies.postAppNotice = { notices.append($0) }
        let uploads = HeldUploads(model)
        let error = APIError.server(status: 413, message: "Too large")
        uploads.nextError = error

        let upload = uploads.start()
        #expect(model.uploads == 1)
        model.leave()
        while !engine.lifecycle.contains("close") { try await Task.sleep(for: .milliseconds(10)) }

        #expect(notices == [String(localized: "Not uploaded: \(error.userMessage)")])
        #expect(await upload.value == false)
        #expect(engine.inserted.isEmpty)
        #expect(model.uploads == 0)
    }

    /// An upload that ends while the app isn't in front keeps its block on the device before it says it arrived: iOS
    /// may end the app from then on, and the block was only in the editor's memory.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func anUploadBehindTheFrontKeepsItsBlock(isInFront: Bool) async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let model = try Self.model(engine)
        engine.sendDocument()
        model.dependencies.isInFront = { isInFront }
        let uploads = HeldUploads(model)

        let upload = uploads.start()
        try await uploads.finish()

        #expect(await upload.value)
        #expect(engine.lifecycle == (isInFront ? [] : ["save after 0"]))
    }

    /// An upload the page can no longer take (refused, the page went to the trash or became a database meanwhile) is told
    /// to the whole app: the file reached the server, but not the page, without a word.
    @Test(.timeLimit(.minutes(1))) func uploadThePageCannotTakeIsToldAppWide() async throws {
        let engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"])]))
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p","title":"Notizen"}"#.utf8))
        let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        var notices: [String] = []
        model.dependencies.postAppNotice = { notices.append($0) }
        let uploads = HeldUploads(model)
        engine.failsNextInsert = true

        let refused = uploads.start()
        try await uploads.finish()
        while notices.isEmpty { try await Task.sleep(for: .milliseconds(10)) }

        #expect(await refused.value == false, "a photo from the camera is then saved")
        let taken = uploads.start()
        try await uploads.finish()
        #expect(await taken.value)
        let title = try #require(page.title)
        #expect(notices == [String(localized: "The upload couldn't be added to “\(title)”.")])
    }
}

/// Uploads through a model's `upload` that wait, as on their way to the server, until the test finishes them in order.
final class HeldUploads {
    private let model: DocumentModel
    private var waiting: [CheckedContinuation<Void, Never>] = []
    /// What the next upload throws instead of reaching the server.
    var nextError: Error?

    init(_ model: DocumentModel) {
        self.model = model
        model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        model.dependencies.sendUpload = { [self] file in
            if let error = nextError {
                nextError = nil
                throw error
            }
            await withCheckedContinuation { waiting.append($0) }
            return Attachment(id: UUID().uuidString, fileName: file.fileName, mimeType: file.mimeType)
        }
    }

    /// One file, to the end of the page.
    @discardableResult
    func start() -> Task<Bool, Never> {
        model.upload(1, to: MediaTarget(placement: .end, asAttachment: true)) { _, _ in
            UploadFile(fileURL: FileManager.default.temporaryDirectory.appending(path: "held-upload-\(UUID().uuidString)/file"),
                       fileName: "a.pdf", mimeType: "application/pdf")
        }
    }

    /// Lets the oldest upload finish, once it is on its way.
    func finish() async throws {
        while waiting.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        waiting.removeFirst().resume()
    }
}

/// Stand-in for the web engine: changes nothing and records what it is asked to open, save, insert, replace, delete or
/// do to a table.
final class FakeDocumentEngine: DocumentEngine {
    var status = EngineStatus.synced
    var unconfirmedChanges = 0
    /// What the engine holds now (`currentDocument`); `sendDocument` sends it.
    var document: PMNode?
    var participants: [EngineParticipant] = []
    var onDocument: (@MainActor (PMNode) -> Void)?
    var onFailure: (@MainActor (EngineFailure) -> Void)?
    var onTerminated: (@MainActor () -> Void)?
    var onUnsentChangesKept: (@MainActor ((any Error)?) -> Void)?
    var webPage: WebPage? { nil }
    var holdsChanges = false
    var onHeld: (@MainActor (EngineHold) -> Void)?
    /// The connects let go with `release`, in order.
    private(set) var released: [EngineHold] = []
    /// Why saving the unsent changes (`saveUnsentChanges`, `close`) fails, like a full disk; nil keeps them.
    var unsentChangesError: (any Error)?
    private(set) var opened: [String] = []
    /// "open" and "close", saves of what isn't sent, and deletions, in order.
    private(set) var lifecycle: [String] = []
    /// Blocks written with `replaceBlock(_:with:base:expected:)`, and the bases passed with them.
    private(set) var saved: [PMNode] = []
    private(set) var bases: [PMNode?] = []
    /// The expected state passed with each replacement (either kind), in order.
    private(set) var expectations: [PMNode?] = []
    /// Blocks added with `insertBlocks`.
    private(set) var inserted: [(node: PMNode, target: BlockTarget?, position: BlockInsertPosition)] = []
    /// Targets of `replaceBlock(_:withNodes:)`.
    private(set) var replaced: [BlockTarget] = []
    /// The blocks of each `replaceBlock(_:withNodes:)`.
    private(set) var replacedWith: [[PMNode]] = []
    private(set) var deleted: [BlockTarget] = []
    /// The type of the block around each of them that went instead; nil for the block itself.
    private(set) var deletedAround: [String?] = []
    /// What `deleteBlock` answers.
    var deletionResult = EngineResult.applied
    /// The next save waits until the test resumes `heldSave`, like a slow engine roundtrip.
    var holdsNextSave = false
    private(set) var heldSave: CheckedContinuation<Void, Never>?
    /// The next save of the unsent changes waits until the test resumes `heldUnsentSave`, like the engine's answer
    /// that takes up to 2 s while the server hasn't confirmed them.
    var holdsNextUnsentSave = false
    private(set) var heldUnsentSave: CheckedContinuation<Void, Never>?
    /// Runs mid-insert or mid-replace (saves too): the test changes `document` and delivers events there.
    var whileInserting: (() -> Void)?
    /// Runs during `open`, e.g. to send the opened engine's first document.
    var whileOpening: (() -> Void)?
    /// The next `insertBlocks` is refused, like one at a block a collaborator just deleted.
    var failsNextInsert = false
    /// Saves fail, like a server refusing them.
    var refusesSaves = false
    /// Saves find no engine, like one whose web process just ended.
    var savesUnavailable = false
    /// Runs once when the next replacement arrives, before it is checked against its expected state: a collaborator's
    /// edit that lands between reading a block and replacing it.
    var collaboratorEdit: (() -> Void)?
    /// What `undo` and `redo` answer.
    var historyResult = EngineResult.applied
    /// Targets of `setAttributes`, the attributes it set, and what it answers.
    private(set) var attributeTargets: [BlockTarget] = []
    private(set) var attributeValues: [[String: JSONValue]] = []
    var attributesResult = EngineResult.applied
    /// Table commands, with the table and the cell they ran on.
    private(set) var tableCommands: [(target: BlockTarget, cell: [Int], command: [String: JSONValue])] = []
    /// What `tableCommand` returns: the path of the cell for the cursor afterwards; nil refuses the command.
    var tableFocus: [Int]? = [0, 0, 0]
    /// `tableCommand` finds no engine to take it.
    var tableCommandsUnavailable = false

    init(document: PMNode) {
        self.document = document
    }

    /// Sends `document` (set to `next` first, if given), as the engine sends one after a change.
    func sendDocument(_ next: PMNode? = nil) {
        if let next { document = next }
        if let document { onDocument?(document) }
    }

    func replaceBlock(_ target: BlockTarget, with node: PMNode, base: PMNode?, expected: PMNode?) async -> EngineResult {
        saved.append(node)
        bases.append(base)
        if let refusal = check(target, expected) { return refusal }
        whileInserting?()
        if holdsNextSave {
            holdsNextSave = false
            await withCheckedContinuation { heldSave = $0 }
            heldSave = nil
        }
        return savesUnavailable ? .unavailable : refusesSaves ? .refused : .applied
    }

    /// Refused, as the engine refuses it, when the target changed from `expected` (after `collaboratorEdit`).
    private func check(_ target: BlockTarget, _ expected: PMNode?) -> EngineResult? {
        expectations.append(expected)
        collaboratorEdit?()
        collaboratorEdit = nil
        guard let expected else { return nil }
        return block(at: target) == expected ? nil : .refused
    }

    /// The path of the block at `target` in this document.
    private func path(of target: BlockTarget) -> [Int]? {
        func find(_ node: PMNode, _ id: String, _ path: [Int]) -> [Int]? {
            for (index, child) in node.children.enumerated() {
                if child.string("id") == id { return path + [index] }
                if let found = find(child, id, path + [index]) { return found }
            }
            return nil
        }
        guard let document else { return nil }
        switch target {
        case .id(let id, _): return find(document, id, [])
        case .path(let path, _): return block(at: target) == nil ? nil : path
        }
    }

    private func block(at target: BlockTarget) -> PMNode? {
        func find(_ node: PMNode, _ id: String) -> PMNode? {
            for child in node.children {
                if child.string("id") == id { return child }
                if let found = find(child, id) { return found }
            }
            return nil
        }
        guard let document else { return nil }
        switch target {
        case .id(let id, _): return find(document, id)
        case .path(let path, let type):
            var node = document
            for index in path {
                guard node.children.indices.contains(index) else { return nil }
                node = node.children[index]
            }
            return type == nil || node.type == type ? node : nil
        }
    }

    func open(pageId: String) async throws {
        opened.append(pageId)
        lifecycle.append("open")
        whileOpening?()
    }
    func release(_ hold: EngineHold) async {
        released.append(hold)
    }
    func close() {
        lifecycle.append("close")
        reportUnsentChanges()
    }
    /// With the number of block saves before it; a held one (`holdsNextUnsentSave`) adds "saved" once the test lets it
    /// end.
    func saveUnsentChanges() async {
        lifecycle.append("save after \(saved.count)")
        if holdsNextUnsentSave {
            holdsNextUnsentSave = false
            await withCheckedContinuation { heldUnsentSave = $0 }
            heldUnsentSave = nil
            lifecycle.append("saved")
        }
        reportUnsentChanges()
    }
    /// As the engine reports a save that had something to keep.
    private func reportUnsentChanges() {
        if unconfirmedChanges > 0 { onUnsentChangesKept?(unsentChangesError) }
    }
    /// Called as the page reads the document: what arrives just then.
    var whileReading: (() -> Void)?
    func currentDocument() async -> PMNode? {
        whileReading?()
        return document
    }
    func replaceBlock(_ target: BlockTarget, withNodes nodes: [PMNode], expected: PMNode?) async -> EngineResult {
        replaced.append(target)
        replacedWith.append(nodes)
        if let refusal = check(target, expected) { return refusal }
        whileInserting?()
        return .applied
    }
    func insertBlocks(_ nodes: [PMNode], relativeTo target: BlockTarget?, position: BlockInsertPosition) async -> EngineResult {
        if failsNextInsert {
            failsNextInsert = false
            return .refused
        }
        if savesUnavailable { return .unavailable }
        inserted += nodes.map { ($0, target, position) }
        whileInserting?()
        return .applied
    }
    /// As `insertBlocks` or `replaceBlock(_:withNodes:expected:)`, with the first block's path where this document puts
    /// it, as the engine finds its target before it inserts (before `whileInserting`).
    func placeBlocks(_ nodes: [PMNode], at target: BlockTarget?, position: BlockPlace.Position, expected: PMNode?, inside: [Int]?) async
        -> (result: EngineResult, path: [Int]?) {
        var placed: [Int]?
        if let target {
            placed = path(of: target)
            if position == .after, let path = placed { placed = Array(path.dropLast()) + [path[path.count - 1] + 1] }
        } else if let document {
            placed = [document.children.last?.type == "footnotes" ? document.children.count - 1 : document.children.count]
        }
        let result = switch (position, target) {
        case (.replace, let target?): await replaceBlock(target, withNodes: nodes, expected: expected)
        case (.replace, nil): EngineResult.refused
        case (.before, _): await insertBlocks(nodes, relativeTo: target, position: .before)
        case (.after, _): await insertBlocks(nodes, relativeTo: target, position: .after)
        }
        return (result, result.isApplied ? placed.map { $0 + (inside ?? []) } : nil)
    }
    func deleteBlock(_ target: BlockTarget, around type: String?) async -> EngineResult {
        deleted.append(target)
        deletedAround.append(type)
        lifecycle.append("delete after \(saved.count)")
        return deletionResult
    }
    /// The list items moved a level in or out, as the model sent them, and what the engine says about the active one.
    private(set) var itemLevelMoves: [(target: BlockTarget, inward: Bool)] = []
    var itemLevelResult = EngineResult.applied
    func moveItemLevel(_ target: BlockTarget, inward: Bool) async -> EngineResult {
        itemLevelMoves.append((target, inward))
        whileInserting?()
        return itemLevelResult
    }
    var levels: ItemLevels?
    func itemLevels(_ target: BlockTarget) async -> ItemLevels? { levels }
    /// The moves, as the model sent them.
    private(set) var moved: [(target: BlockTarget, destination: BlockTarget, position: BlockInsertPosition)] = []
    func moveBlock(_ target: BlockTarget, to destination: BlockTarget, position: BlockInsertPosition) async -> EngineResult {
        moved.append((target, destination, position))
        return .applied
    }
    func setAttributes(_ target: BlockTarget, attributes: [String: JSONValue]) async -> EngineResult {
        attributeTargets.append(target)
        attributeValues.append(attributes)
        return attributesResult
    }
    func tableCommand(_ target: BlockTarget, cell: [Int], command: [String: JSONValue]) async -> (result: EngineResult, focus: [Int]?) {
        if tableCommandsUnavailable { return (.unavailable, nil) }
        tableCommands.append((target, cell, command))
        whileInserting?()
        return (tableFocus == nil ? .refused : .applied, tableFocus)
    }
    func undo() async -> EngineResult { historyResult }
    func redo() async -> EngineResult { historyResult }
    /// Return, Backspace and conversions as the model sent them. Where their lines go is the engine's
    /// (Engine/tools/keys-check.ts, conversions-check.ts); here the test says where the cursor goes, and `whileInserting`
    /// sets the document they leave.
    private(set) var enters: [(target: BlockTarget, node: PMNode, after: [PMNode], base: PMNode?)] = []
    var enterResult = KeyResult.moved(EngineCursor(path: [1], offset: 0))
    /// Awaited before `enter` and `enterLines` answer, like a slow engine roundtrip.
    var enterWaits: (() async -> Void)?
    func enter(_ target: BlockTarget, keeping node: PMNode, after: [PMNode], base: PMNode?) async -> KeyResult {
        enters.append((target, node, after, base))
        await enterWaits?()
        if refusesSaves { return .refused }
        if savesUnavailable { return .unavailable }
        whileInserting?()
        return enterResult
    }
    /// Several lines at once (`enterLines`), as the model sent them; answered like `enter`.
    private(set) var enteredLines: [(target: BlockTarget, node: PMNode, lines: [[PMNode]], base: PMNode?)] = []
    func enterLines(_ target: BlockTarget, keeping node: PMNode, lines: [[PMNode]], base: PMNode?) async -> KeyResult {
        enteredLines.append((target, node, lines, base))
        await enterWaits?()
        if refusesSaves { return .refused }
        if savesUnavailable { return .unavailable }
        whileInserting?()
        return enterResult
    }
    private(set) var backspaces: [(target: BlockTarget, node: PMNode)] = []
    var backspaceResult = BackspaceResult.done(.nothing, cursor: nil)
    /// Awaited before `backspace` answers, like `enterWaits`.
    var backspaceWaits: (() async -> Void)?
    /// The base each Backspace passed.
    private(set) var backspaceBases: [PMNode?] = []
    /// The marked block each Backspace named.
    private(set) var backspaceMarks: [[Int]?] = []
    func backspace(_ target: BlockTarget, holding node: PMNode, base: PMNode?, marked: [Int]?) async -> BackspaceResult {
        backspaces.append((target, node))
        backspaceBases.append(base)
        backspaceMarks.append(marked)
        await backspaceWaits?()
        whileInserting?()
        return backspaceResult
    }
    private(set) var converted: [(target: BlockTarget, kind: String)] = []
    var convertResult = KeyResult.refused
    func convert(_ target: BlockTarget, to kind: String) async -> KeyResult {
        converted.append((target, kind))
        whileInserting?()
        await convertWaits?()
        return convertResult
    }
    /// Edits of several blocks, with the ends they were made on, and what the engine makes of each; it refuses without.
    private(set) var rangeEdits: [(start: RangeEnd, end: RangeEnd, edit: RangeEdit)] = []
    var editsRange: ((RangeEdit) -> RangeResult)?
    func editRange(from start: RangeEnd, to end: RangeEnd, _ edit: RangeEdit) async -> RangeResult {
        rangeEdits.append((start, end, edit))
        whileInserting?()
        return editsRange?(edit) ?? .refused
    }
    var selectionState: RangeState?
    func rangeState(from start: RangeEnd, to end: RangeEnd) async -> RangeState? { selectionState }
    /// Awaited before `convert` answers, like a slow engine roundtrip.
    var convertWaits: (() async -> Void)?
    /// What a line can turn into, as the engine would say; nothing said by default.
    var conversionKinds: Set<String>?
    func conversions(_ target: BlockTarget) async -> Set<String>? { conversionKinds }
    /// Targets of ⌘⌥D's toggle, and what it answers.
    private(set) var toggledDetails: [BlockTarget] = []
    var toggleDetailsResult = KeyResult.refused
    func toggleDetails(_ target: BlockTarget) async -> KeyResult {
        toggledDetails.append(target)
        return toggleDetailsResult
    }
    /// Column counts set, unsynced sources and replaced embeds, as the model sent them.
    private(set) var columnCounts: [(target: BlockTarget, count: Int)] = []
    func setColumnCount(_ target: BlockTarget, count: Int) async -> EngineResult {
        columnCounts.append((target, count))
        return .applied
    }
    private(set) var unsynced: [BlockTarget] = []
    func unsync(_ target: BlockTarget) async -> EngineResult {
        unsynced.append(target)
        return .applied
    }
    private(set) var replacedReferences: [(path: [Int], sourcePageId: String, transclusionId: String, nodes: [PMNode])] = []
    func replaceReference(at path: [Int], sourcePageId: String, transclusionId: String, with nodes: [PMNode]) async -> EngineResult {
        replacedReferences.append((path, sourcePageId, transclusionId, nodes))
        whileInserting?()
        return .applied
    }
    /// Comments whose marks `unsetComment` removed.
    private(set) var unsetComments: [String] = []
    func unsetComment(_ commentId: String) async -> EngineResult {
        unsetComments.append(commentId)
        return .applied
    }
    /// Comments whose marks `setCommentResolved` set, and how.
    private(set) var resolvedComments: [String: Bool] = [:]
    func setCommentResolved(_ commentId: String, resolved: Bool) async -> EngineResult {
        resolvedComments[commentId] = resolved
        return .applied
    }
    /// What Backspace does, as the engine would tell the model in advance; nothing said by default.
    var plans: BackspacePlans?
    func backspacePlans(_ target: BlockTarget) async -> BackspacePlans? { plans }
    /// What the schema lets go where, as the test says; everything by default.
    var fitting: ((BlockPlace, [PMNode]) -> Bool)?
    /// The places asked about, with what for each.
    private(set) var fitQuestions: [(place: BlockPlace, candidates: [[PMNode]])] = []
    func fits(_ place: BlockPlace, candidates: [[PMNode]]) async -> [Bool]? {
        fitQuestions.append((place, candidates))
        return candidates.map { fitting?(place, $0) ?? true }
    }
    /// The table commands, by name, that apply to a cell; all by default.
    var tableCommandsApplying: Set<String>?
    /// Each question about table commands: the table, the cell and the commands.
    private(set) var tableQuestions: [(target: BlockTarget, cell: [Int], commands: [[String: JSONValue]])] = []
    func tableCommandsThatApply(_ target: BlockTarget, cell: [Int], commands: [[String: JSONValue]]) async -> [Bool]? {
        tableQuestions.append((target, cell, commands))
        return commands.map { command in tableCommandsApplying.map { $0.contains(command["name"]?.stringValue ?? "") } ?? true }
    }
}
