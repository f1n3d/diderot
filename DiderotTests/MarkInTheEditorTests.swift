import SwiftUI
import Testing
import UniformTypeIdentifiers
import DocmostKit
@testable import Diderot

/// Return, Backspace and a Markdown mark typed in the editor itself (`ActiveTextEditor` in a window), with keys coming
/// faster than SwiftUI's updates, as XCUITest's do in test94 (about 6 ms apart). One test at a time: each focuses its own
/// editor, and the first responder is the app's.
@MainActor @Suite(.serialized) struct MarkInTheEditorTests {
    /// Letters typed right after Return go into the new line, whatever the pace: all keys before SwiftUI's next update, one
    /// a frame, and in between. The text view still showed the line before, and its text came along into the new line
    /// ("EinsZwei"), or letters were lost.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 4, 8, 16, 30])
    func lettersTypedRightAfterReturnGoIntoTheNewLine(pace: Int) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        try await editor.type("Eins\nZwei\nDrei", pace: pace)
        await until(timeout: .seconds(10)) { editor.lines == ["Eins", "Zwei", "Drei"] }
        // A moment more: SwiftUI's next update could still put the letters out of order.
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.lines == ["Eins", "Zwei", "Drei"])
        #expect(editor.view.text == "Drei")
        #expect(editor.view.selectedRange == NSRange(location: 4, length: 0), "the caret isn't after the letters")
    }

    /// The caret asked for at the same place again right after it was placed, as by two quick Returns, each to its line's
    /// start: SwiftUI told the editor nothing. The caret stayed hidden, and the keys waited for it for good.
    @Test(.timeLimit(.minutes(1))) func theCaretGoesToTheSamePlaceAgain() async throws {
        let editor = try await Editor(PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Milch")]))
        defer { editor.close() }
        let model = editor.model
        await until { model.cursorRequest == nil }
        for _ in 1...3 {
            // SwiftUI has shown that nothing is asked for.
            try await Task.sleep(for: .milliseconds(100))
            model.cursorRequest = .offset(2)
            while model.cursorRequest != nil { await Task.yield() }
            model.cursorRequest = .offset(2)
            try #require(await until(timeout: .seconds(3)) { model.cursorRequest == nil }, "the caret isn't placed the second time")
        }
        #expect(await until(timeout: .seconds(3)) { editor.view.selectedRange == NSRange(location: 2, length: 0) })
    }

    /// Pictures pasted into a line are uploaded in their order and go below it, and the text pasted with them into it; a
    /// GIF stays one. The line got an invisible character for each (audit of December 31, 2026). One named after HTML with
    /// nothing else in it, as from a browser on a Mac, was lost.
    @Test(.timeLimit(.minutes(1))) func pastedPicturesGoBelowTheLine() async throws {
        let editor = try await Editor(PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Milch")]))
        defer { editor.close() }
        var uploads: [String] = []
        editor.model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        editor.model.dependencies.sendUpload = { file in
            uploads.append(file.mimeType)
            return Attachment(id: UUID().uuidString, fileName: file.fileName, mimeType: file.mimeType)
        }
        try #require(await until { editor.model.cursorRequest == nil })
        let pictures = try [[UTType.png], [.html, .gif], [.heic]].map { forms in
            UploadFileTests.copied(try forms.map { ($0, $0 == .html ? Data("<img src='a.gif'>".utf8) : try UploadFileTests.image($0, location: false)) })
        }
        editor.view.paste(itemProviders: [NSItemProvider(object: " und Brot" as NSString)] + pictures)
        try #require(await until(timeout: .seconds(10)) { editor.engine.inserted.count == 3 })
        #expect(uploads == ["image/png", "image/gif", "image/jpeg"])
        #expect(editor.engine.inserted.allSatisfy { $0.node.type == "image" && $0.target == .id("a") && $0.position == .after })
        editor.press("!")
        #expect(await until(timeout: .seconds(5)) { editor.engine.saved.last?.plainText == "Milch und Brot!" })
    }

    /// A picture whose HTML comes late, as from a Mac over the shared clipboard, stays with the line it was pasted into, also
    /// once another one is edited or none: it went below the other one, or nowhere without a word.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aPictureThatComesLateStaysWithItsLine(done: Bool) async throws {
        let editor = try await Editor(PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Milch")]))
        defer { editor.close() }
        let other = PMNode(type: "paragraph", attrs: ["id": "b"], content: [PMNode(type: "text", text: "Brot")])
        editor.engine.sendDocument(PMNode(type: "doc", content: editor.model.document.children + [other]))
        editor.model.dependencies.serverURL = URL(string: "https://docs.example.com")!
        editor.model.dependencies.sendUpload = { Attachment(id: "i", fileName: $0.fileName, mimeType: $0.mimeType) }
        try #require(await until { editor.model.cursorRequest == nil })
        let item = NSItemProvider(), png = try UploadFileTests.image(.png, location: false)
        item.registerDataRepresentation(for: .html, visibility: .all) { completion in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { completion(Data("<img src='a.png'>".utf8), nil) }
            return nil
        }
        item.registerDataRepresentation(for: .png, visibility: .all) { $0(png, nil); return nil }

        editor.view.paste(itemProviders: [item])
        await editor.turn()
        if done { editor.model.deactivate() } else { editor.model.activate(NodeRef(path: [1], node: other), node: other) }
        #expect(await until(timeout: .seconds(10)) { editor.engine.inserted.map(\.target) == [.id("a")] })
    }

    /// A picture in rich text pasted into code leaves no invisible character, in the editor either, which counts the cursor's
    /// place as the saved code does. The same character in the code itself stays.
    @Test(.timeLimit(.minutes(1))) func aPictureInRichTextLeavesNothingInCode() async throws {
        let editor = try await Editor(PMNode(type: "codeBlock", content: [PMNode(type: "text", text: "a\u{FFFC}b")]))
        defer { editor.close() }
        try #require(await until { editor.model.cursorRequest == nil })
        let rich = NSMutableAttributedString(string: "x")
        rich.append(NSAttributedString(attachment: NSTextAttachment(image: try #require(UIImage(systemName: "star")))))
        rich.append(NSAttributedString(string: "y"))
        editor.view.paste(itemProviders: [NSItemProvider(object: "z" as NSString), NSItemProvider(object: rich)])
        #expect(await until(timeout: .seconds(5)) { editor.engine.saved.last?.plainText == "a\u{FFFC}b z xy" })
        #expect(editor.model.activeCode == "a\u{FFFC}b z xy")
    }

    /// The keyboard offers no Genmoji, which a page can't hold: the line showed it, and an invisible character was saved.
    @Test(.timeLimit(.minutes(1))) func theEditorTakesNoGenmoji() async throws {
        let editor = try await Editor()
        defer { editor.close() }
        #expect(await until(timeout: .seconds(5)) { !editor.view.supportsAdaptiveImageGlyph })
        try await editor.type("Eins\nZwei", pace: 30)
        await until(timeout: .seconds(10)) { editor.lines == ["Eins", "Zwei"] }
        #expect(!editor.view.supportsAdaptiveImageGlyph)
    }

    /// The keyboard hears of letters that waited: it didn't type them, and stayed at the line's start, with capital letters.
    @Test(.timeLimit(.minutes(1))) func theKeyboardHearsOfLettersThatWaited() async throws {
        let editor = try await Editor()
        defer { editor.close() }
        let keyboard = Keyboard()
        editor.view.inputDelegate = keyboard
        try await editor.type("Eins\nZwei", pace: 0)
        await until(timeout: .seconds(10)) { editor.lines == ["Eins", "Zwei"] }
        #expect(keyboard.heard.last == "Zwei")
    }

    /// The line is left while letters wait for its turn, by Done or a tap into another line: they are saved with it, and
    /// don't go into the other one.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aLineLeftMeanwhileKeepsItsLetters(done: Bool) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        let other = PMNode(type: "paragraph", attrs: ["id": "b"])
        editor.engine.sendDocument(PMNode(type: "doc", content: [PMNode(type: "paragraph", attrs: ["id": "a"]), other]))
        editor.engine.convertResult = .moved(EngineCursor(path: [0], offset: 0))
        try await editor.type("- Milch", pace: 0)
        await until { !editor.engine.converted.isEmpty }
        #expect(editor.view.text.isEmpty, "the letters didn't wait")
        if done { editor.model.deactivate() } else { editor.model.activate(NodeRef(path: [1], node: other), node: other) }
        await editor.turn()
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.engine.saved.last?.plainText == "Milch")
        #expect(editor.engine.saved.last?.string("id") == "a")
        #expect(String(editor.model.activeText.characters).isEmpty || done, "the letters went into the other line")
    }

    /// Left right after Return, before its line is there: what was typed for it stays behind a break in the line before. An
    /// accent of its own joins its letter (the caret was counted past the end).
    @Test(.timeLimit(.minutes(1))) func leftRightAfterReturnTheLettersStay() async throws {
        let editor = try await Editor()
        defer { editor.close() }
        try await editor.type("Eins\nZe\u{301}", pace: 0)
        editor.model.deactivate()
        await until { editor.engine.saved.last?.children.count == 3 }
        #expect(editor.engine.saved.last?.children.map(\.type) == ["text", "hardBreak", "text"])
        #expect(editor.engine.saved.last?.children.last?.text == "Ze\u{301}")
    }

    /// Shift-Return behind letters that wait comes after them, and the letters behind it after the break.
    @Test(.timeLimit(.minutes(1))) func anEditorKeyComesAfterTheLettersBeforeIt() async throws {
        let editor = try await Editor()
        defer { editor.close() }
        editor.engine.convertResult = .moved(EngineCursor(path: [0], offset: 0))
        try await editor.type("- Eins", pace: 0)
        TextInputHooks.onKey?(editor.view, .lineBreak)
        try await editor.type("Zwei", pace: 0)
        await editor.turn()
        await until { editor.view.text == "Eins\u{2028}Zwei" }
        #expect(editor.view.text == "Eins\u{2028}Zwei")
        #expect(editor.lines == ["Eins\u{2028}Zwei"])
    }

    /// Return at a line's start, a letter right after it: the line above, empty now, isn't saved on its own 400 ms later. By
    /// then its id is that of the line with the text, as on the web, and the late save emptied it.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 8]) func returnAtALinesStartSavesNothingLate(pace: Int) async throws {
        let editor = try await Editor(PMNode(type: "paragraph", attrs: ["id": "a"], content: [PMNode(type: "text", text: "Hallo")]))
        defer { editor.close() }
        editor.view.selectedRange = NSRange(location: 0, length: 0)
        try await Task.sleep(for: .milliseconds(100))
        try await editor.type("\nx", pace: pace)
        await until { editor.view.text == "xHallo" }
        try await Task.sleep(for: .milliseconds(700))
        #expect(editor.view.text == "xHallo")
        #expect(!editor.engine.saved.contains { $0.string("id") == "a" }, "the line above was saved again")
    }

    /// "---" makes a divider, and what is typed on goes into the line below it.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 8]) func lettersAfterADividersMarkGoBelowIt(pace: Int) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        try await editor.type("---abc", pace: pace)
        await until { editor.view.text == "abc" }
        #expect(editor.view.text == "abc")
        #expect(editor.model.active?.ref.id == "below")
    }

    /// Return before a mention and a line break: the letter for the new line goes in as soon as the text view shows
    /// it, not only once the wait for it ends (a second, `goesToAnotherLine`).
    @Test(.timeLimit(.minutes(1))) func aLineWithAMentionKeepsNoLetterWaiting() async throws {
        let rest = [
            PMNode(type: "mention", attrs: ["id": "m", "label": "Test", "entityType": "user", "entityId": "u"]),
            PMNode(type: "hardBreak"), PMNode(type: "text", text: "Ende"),
        ]
        let editor = try await Editor(PMNode(type: "paragraph", attrs: ["id": "a"], content: rest))
        defer { editor.close() }
        editor.view.selectedRange = NSRange(location: 0, length: 0)
        try await Task.sleep(for: .milliseconds(100))
        try await editor.type("\nx", pace: 0)
        let typed = ContinuousClock.now
        await until(timeout: .seconds(5)) { editor.view.text.hasPrefix("x") }
        #expect(typed.duration(to: .now) < .milliseconds(700))
        #expect(editor.view.text.hasPrefix("x") && editor.view.text.hasSuffix("Ende"))
        #expect(editor.model.active?.ref.path == [1])
    }

    /// Backspaces typed on into the line before, as with the key held down: each takes what stands before the caret then.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 8, 30])
    func backspacesGoOnInTheLineBefore(pace: Int) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        try await editor.type("Eins\nZu", pace: 30)
        await until(timeout: .seconds(10)) { editor.lines == ["Eins", "Zu"] }
        try await editor.type("\u{8}\u{8}\u{8}\u{8}\u{8}m", pace: pace)
        await until(timeout: .seconds(10)) { editor.lines == ["Eim"] }
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.lines == ["Eim"])
        #expect(editor.view.text == "Eim")
    }

    /// Letters typed right after a mark wait until the engine has turned the line. Refused, the mark comes back before them.
    @Test(.timeLimit(.minutes(1)), arguments: [0, 8, 16], [true, false])
    func lettersTypedRightAfterAMarkWaitForTheTurn(pace: Int, turns: Bool) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        if turns { editor.engine.convertResult = .moved(EngineCursor(path: [0], offset: 0)) }
        try await editor.type("- Mdliste", pace: pace)
        await until { !editor.engine.converted.isEmpty }
        await editor.turn()
        let expected = turns ? "Mdliste" : "- Mdliste"
        await until(timeout: .seconds(10)) { editor.view.text == expected }
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.view.text == expected)
        #expect(editor.lines == [expected])
        #expect(editor.view.selectedRange == NSRange(location: expected.utf16.count, length: 0), "the caret isn't after the letters")
    }

    /// Keys right after the mark, before SwiftUI's next update, also when the first of them came with the mark. The page
    /// used to take the mark away on its own text and set the caret to the line's start there, which reached the text
    /// view only with that update: a key before it brought the mark back ("- Mdliste…" in test94), or stood behind the
    /// caret, so the next one went in before it ("dliste…M"). Taken away in the text view, the caret went where the mark
    /// had been, before letters typed with it.
    @Test(.timeLimit(.minutes(1)), arguments: [("- ", ["M", "d"]), ("- M", ["d"]), ("``` Md", ["c"])])
    func lettersTypedRightAfterAMarkStayInOrder(typed: String, next: [String]) async throws {
        let editor = try await Editor()
        defer { editor.close() }
        let view = editor.view

        view.insertText(typed)
        // What the editor's `onChange` does with the mark, and the next key right after it, before SwiftUI's next update:
        // in the app SwiftUI brought the page's change to the text view about 30 ms later.
        editor.model.activeTextChanged()
        view.insertText(next[0])
        try await Task.sleep(for: .milliseconds(200))
        for key in next.dropFirst() { view.insertText(key) }
        let expected = String(typed.drop { $0 == "-" || $0 == "`" || $0 == " " }) + next.joined()
        await until(timeout: .seconds(10)) { view.text == expected && String(editor.model.activeText.characters) == expected }
        // A moment more: SwiftUI's next update could still put the letters out of order.
        try await Task.sleep(for: .milliseconds(200))
        #expect(view.text == expected)
        #expect(String(editor.model.activeText.characters) == expected)
        #expect(view.selectedRange == NSRange(location: expected.utf16.count, length: 0), "the caret isn't after the letters")
        await editor.turn()
    }

    /// The mark taken away in the editor's `onChange`, where the text view's report of it comes with SwiftUI's next
    /// update: the engine still gets the line without it, before it turns the line.
    @Test(.timeLimit(.minutes(1))) func theLineTurnsWithoutTheMark() async throws {
        let editor = try await Editor()
        defer { editor.close() }

        editor.view.insertText("- M")
        await until { !editor.engine.converted.isEmpty }
        try #require(!editor.engine.converted.isEmpty, "the mark stays in the line")
        #expect(editor.engine.saved.map(\.plainText) == ["M"], "the line went to the engine with its mark")
        #expect(editor.view.text == "M")
        #expect(editor.view.selectedRange == NSRange(location: 1, length: 0))
        await editor.turn()
    }

    /// Notes the text at each change it is told of.
    private final class Keyboard: NSObject, UITextInputDelegate {
        private(set) var heard: [String?] = []

        func textWillChange(_ input: (any UITextInput)?) {}
        func textDidChange(_ input: (any UITextInput)?) { heard.append((input as? UITextView)?.text) }
        func selectionWillChange(_ input: (any UITextInput)?) {}
        func selectionDidChange(_ input: (any UITextInput)?) {}
        func conversationContext(_ context: UIConversationContext?, didChange input: (any UITextInput)?) {}
    }

    /// An empty paragraph being edited in `ActiveTextEditor`, focused in a window of its own. The engine turns the line
    /// only at `turn()`: until then the editor edits it where it is.
    @MainActor private final class Editor {
        let engine: FakeDocumentEngine
        let model: DocumentModel
        let view: UITextView
        private let window: UIWindow
        private var turns = false

        init(_ line: PMNode = PMNode(type: "paragraph", attrs: ["id": "a"])) async throws {
            engine = FakeDocumentEngine(document: PMNode(type: "doc", content: [line]))
            let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"p"}"#.utf8))
            model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
            engine.sendDocument()
            let ref = NodeRef(path: [0], node: line)
            model.activate(ref, node: line)
            window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = UIHostingController(rootView: ActiveLine(model: model))
            window.makeKeyAndVisible()
            while model.editorTextView == nil { try await Task.sleep(for: .milliseconds(10)) }
            view = try #require(model.editorTextView)
            try #require(view.window === window, "another test's editor has the focus")
            // Weak: a test that ends early leaves the engine waiting, which then ends with the editor.
            engine.convertWaits = { [weak self] in
                while let self, !self.turns { try? await Task.sleep(for: .milliseconds(10)) }
            }
        }

        /// Types the keys, a Backspace as U+0008, `pace` milliseconds apart; the engine splits and joins lines as it does.
        func type(_ keys: String, pace: Int) async throws {
            engine.whileInserting = { [weak self] in self?.answer() }
            await until { self.model.cursorRequest == nil }
            if !model.isSwitchingByTyping { try await Task.sleep(for: .milliseconds(50)) }
            for key in keys {
                press(key)
                if pace > 0 { try await Task.sleep(for: .milliseconds(pace)) }
            }
        }

        /// As the keyboard types a key: it asks the text view's delegate first, which `insertText` alone doesn't.
        func press(_ key: Character) {
            if key == "\u{8}" { return view.deleteBackward() }
            guard view.delegate?.textView?(view, shouldChangeTextIn: view.selectedRange, replacementText: String(key)) ?? true else { return }
            view.insertText(String(key))
        }

        /// The page's lines, the active one as the editor has it.
        var lines: [String] {
            model.document.children.enumerated().map { $0.offset == model.active?.ref.path.first ? String(model.activeText.characters) : $0.element.plainText }
        }

        private var answered = (enters: 0, backspaces: 0, replaced: 0)
        private func answer() {
            var blocks = engine.document?.children ?? []
            if engine.enters.count > answered.enters, let enter = engine.enters.last {
                answered.enters += 1
                let index = blocks.firstIndex { $0.string("id") == enter.node.string("id") } ?? 0
                blocks[index] = enter.node
                blocks.insert(PMNode(type: "paragraph", attrs: ["id": .string("n\(answered.enters)")], content: enter.after.isEmpty ? nil : enter.after), at: index + 1)
                engine.enterResult = .moved(EngineCursor(path: [index + 1], offset: 0))
            } else if engine.backspaces.count > answered.backspaces, let line = engine.backspaces.last?.node {
                answered.backspaces += 1
                guard let index = blocks.firstIndex(where: { $0.string("id") == line.string("id") }), index > 0 else { return }
                let before = blocks[index - 1], at = before.plainText.utf16.count
                let content = before.children + line.children
                blocks[index - 1] = PMNode(type: before.type, attrs: before.attrs, content: content.isEmpty ? nil : content)
                blocks.remove(at: index)
                engine.backspaceResult = .done(.join([index - 1]), cursor: EngineCursor(path: [index - 1], offset: at))
            }
            if engine.replacedWith.count > answered.replaced, let nodes = engine.replacedWith.last {
                // In the first line's place, a paragraph below it.
                answered.replaced += 1
                blocks.replaceSubrange(0...0, with: nodes.map { $0.type == "paragraph" ? PMNode(type: "paragraph", attrs: ["id": "below"]) : $0 })
            }
            engine.document = PMNode(type: "doc", content: blocks)
        }

        /// The page's one editor, on the active line (`PageEditor`).
        private struct ActiveLine: View {
            let model: DocumentModel
            var body: some View {
                if let active = model.active { ActiveTextEditor(model: model, ref: active.ref, font: .body) }
            }
        }

        /// Lets the engine turn the line, and waits until the page is done with it.
        func turn() async {
            turns = true
            while model.isSwitchingByTyping { try? await Task.sleep(for: .milliseconds(10)) }
        }

        func close() {
            window.isHidden = true
        }
    }
}
