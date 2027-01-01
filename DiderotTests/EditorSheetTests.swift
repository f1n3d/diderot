import SwiftUI
import Testing
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    /// The sheets over a line being edited, used by their own fields and buttons, while the engine ends and starts again
    /// beneath them (iOS ends its web process while another app is in front), or a collaborator deletes the line. They
    /// closed as if they had written, and the comment went out without its mark.
    @Suite struct EditorSheets: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// SwiftUI builds its accessibility tree only while assistive technology is on, so `button(in:)` finds nothing
        /// on a simulator that never had it. Turns it on for this process as XCUITest does (private, test target only).
        private static let accessibilityOn: Void = {
            let handle = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
            for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
                if let symbol = dlsym(handle, name) { unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(1) }
            }
        }()

        init() { _ = Self.accessibilityOn }

        enum Kind: CaseIterable {
            case status, inlineFormula, formula, embed, link, comment, selectionLink, selectionComment

            /// On text selected on the page, not in the line being edited.
            var isOnSelection: Bool { [.selectionLink, .selectionComment].contains(self) }
            var isComment: Bool { [.comment, .selectionComment].contains(self) }

            var typed: String {
                switch self {
                case .status: "Offen"
                case .inlineFormula, .formula: "x^2"
                case .embed: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
                case .link, .selectionLink: "https://example.com"
                case .comment, .selectionComment: "Stimmt das?"
                }
            }

            var button: String {
                switch self {
                case .status, .inlineFormula, .formula: String(localized: "Insert")
                case .embed: String(localized: "Embed link")
                case .link, .selectionLink: String(localized: "Apply")
                case .comment, .selectionComment: String(localized: "Send")
                }
            }
        }

        /// While the engine is away the sheet stays with what was typed and says so, and no comment goes out. Once it is
        /// back, the same sheet writes into the same line or selection, and the keyboard goes back there.
        @Test(arguments: Kind.allCases) func aSheetWritesOnceTheEngineIsBack(kind: Kind) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(kind)

            page.engineEnds()
            try await page.press(kind.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
            #expect(page.host.presentedViewController === sheet && page.text(in: sheet) == kind.typed)
            #expect(page.posted.isEmpty && !page.wrote(kind))

            await page.dismissAlert(of: sheet)
            await page.engineIsBack(with: EditedPage.document)
            #expect(page.model.isEditable && page.model.active?.ref.id == (kind.isOnSelection ? nil : "b"))
            try await page.press(kind.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.wrote(kind) }, "not written once the engine is back")
            #expect(await until(timeout: .seconds(10)) { page.host.presentedViewController == nil }, "the sheet stays")
            #expect(page.posted == (kind.isComment ? ["create"] : []))
            #expect(await until(timeout: .seconds(10)) {
                kind.isOnSelection ? page.model.selectionView?.isFirstResponder == true : page.model.editorTextView?.isFirstResponder == true
            }, "the keyboard doesn't come back")
        }

        /// The line is deleted meanwhile: what goes into it stays in its sheet, which says so, and no comment goes out. A
        /// block goes in beside the place the line had.
        @Test(arguments: Kind.allCases) func aSheetWhoseLineIsDeletedSaysSo(kind: Kind) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(kind)

            page.engine.sendDocument(PMNode(type: "doc", content: [EditedPage.document.children[0]]))
            #expect(page.model.active == nil)
            try await page.press(kind.button, in: sheet)
            if kind == .formula || kind == .embed {
                #expect(await until(timeout: .seconds(10)) { page.wrote(kind) })
            } else {
                #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
                #expect(page.host.presentedViewController === sheet && page.text(in: sheet) == kind.typed)
            }
            #expect(page.posted.isEmpty)
        }

        /// A collaborator rewrites the line while the engine is away: the sheet writes nothing over their text. It stays and
        /// says so, and once it is cancelled their text shows.
        @Test(arguments: [Kind.status, .inlineFormula, .link, .comment]) func aSheetLeavesALineRewrittenMeanwhile(kind: Kind) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(kind)

            page.engineEnds()
            let rewritten = EditedPage.document(with: "Morgen um neun geht es los.")
            await page.engineIsBack(with: rewritten)
            #expect(page.model.isEditable)
            try await page.press(kind.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
            #expect(page.host.presentedViewController === sheet && page.text(in: sheet) == kind.typed)

            await page.dismissAlert(of: sheet)
            try await page.press(String(localized: "Cancel"), in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.host.presentedViewController == nil })
            #expect(page.model.active == nil && page.model.document == rewritten)
            #expect(page.posted.isEmpty && page.engine.saved.isEmpty)
        }

        /// A collaborator deletes or rewords the passage, and its line stays: no comment goes out, as its mark would bring
        /// the words back. It went out.
        @Test(arguments: ["Hallo ", "Hallo Erde"]) func aCommentWhosePassageLeftItsLineSaysSo(now: String) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(.comment)

            page.engine.sendDocument(EditedPage.document(with: now))
            try await page.press(Kind.comment.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
            #expect(page.host.presentedViewController === sheet && page.text(in: sheet) == Kind.comment.typed)
            #expect(page.posted.isEmpty && page.engine.saved.isEmpty)
        }

        /// Another line is edited than the one the link sheet opened on, as when Return was still on its way: it closes, as
        /// its address would go into the wrong line.
        @Test func theLinkSheetClosesOverAnotherLine() async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            _ = try await page.open(.link)
            let other = EditedPage.document.children[0]
            page.model.activate(NodeRef(path: [0], node: other), node: other)
            #expect(await until(timeout: .seconds(10)) { page.host.presentedViewController == nil })
            #expect(page.engine.saved.isEmpty)
        }

        /// What is typed in the comment sheet is kept on the device by itself: a send that fails, also as the session has
        /// ended (401), leaves it there, and sent or cancelled it is gone and doesn't come back. What was typed on while it
        /// went out stays, without the words already sent; a word corrected then doesn't.
        @Test(arguments: [(nil, "Stimmt das? Ja", "Ja"), (nil, "Stimmt dass?", ""), (500, "Stimmt das? Ja", ""), (401, "Stimmt das? Ja", "")])
        func aCommentIsKeptUntilItIsSentOrCancelled(failure: Int?, now: String, rest: String) async throws {
            let session = try await sessionOnA()
            let store = try #require(session.ready?.unsentChanges)
            defer { UnsentChanges.removeAll(server: a) }
            let page = try await EditedPage(signedIn: session)
            defer { page.close() }
            let key = CacheKey.inlineCommentDraft(page.comments.pageId)
            func kept() async -> String? { await NoteDraft(key: key, store: store).kept() }
            let sheet = try await page.open(.comment)
            for _ in 0..<100 where await kept() != Kind.comment.typed { try await Task.sleep(for: .milliseconds(50)) }
            #expect(await kept() == Kind.comment.typed, "not kept while it is typed")

            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in page.comments.inlineDraft = now } }
            if let failure {
                StubURLProtocol.status.withLock { $0 = failure }
                StubURLProtocol.body.withLock { $0 = #"{"statusCode": \#(failure), "message": "No"}"# }
                try await page.press(Kind.comment.button, in: sheet)
                await until(timeout: .seconds(10)) { page.posted == ["create"] && !page.comments.isSendingInline }
                StubURLProtocol.status.withLock { $0 = 200 }
                #expect((session.ready == nil) == (failure == 401))
                #expect(page.text(in: sheet) == now)
                await page.comments.keepDraftNow()
                #expect(await kept() == now)
                try await page.press(String(localized: "Cancel"), in: sheet)
            } else {
                try await page.press(Kind.comment.button, in: sheet)
            }
            #expect(await until(timeout: .seconds(10)) { page.host.presentedViewController == nil })
            await page.comments.keepDraftNow()
            #expect(page.comments.inlineDraft == rest)
            #expect(await kept() == (rest.isEmpty ? nil : rest))
        }

        /// The page is open in two windows, which share the comment: while one sends it, the other can't send it again.
        @Test func aCommentGoesOutOnceFromTwoWindows() async throws {
            let session = try await sessionOnA()
            defer { UnsentChanges.removeAll(server: a) }
            let other = try await EditedPage(signedIn: session)
            defer { other.close() }
            let otherSheet = try await other.open(.comment)
            other.comments.inlineDraft = ""
            let page = try await EditedPage(signedIn: session, sharing: other.comments)
            defer { page.close() }
            let sheet = try await page.open(.comment)
            #expect(await until(timeout: .seconds(10)) { other.isOn(Kind.comment.button, in: otherSheet) })

            var offMeanwhile = false
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                offMeanwhile = await until(timeout: .seconds(10)) { !other.isOn(Kind.comment.button, in: otherSheet) }
            } }
            try await page.press(Kind.comment.button, in: sheet)
            #expect(await until(timeout: .seconds(20)) { page.host.presentedViewController == nil })
            #expect(offMeanwhile && other.text(in: otherSheet) == "")
            #expect(page.posted == ["create"])
        }

        /// The engine ends, or a collaborator deletes the passage, while the comment is going out: taken back, it isn't left
        /// without a passage, and its text stays in the sheet to be sent again.
        @Test(arguments: [true, false]) func aCommentWhosePassageGoesWhileItIsSentIsTakenBack(engineEnds: Bool) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(.comment)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                if engineEnds { page.engineEnds() } else { page.engine.sendDocument(EditedPage.document(with: "Hallo ")) }
            } }

            try await page.press(Kind.comment.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.posted == ["create", "delete"] })
            #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
            #expect(page.host.presentedViewController === sheet && page.text(in: sheet) == Kind.comment.typed)
            #expect(!page.wrote(.comment))
        }

        /// The connection goes as well, so the comment can't be taken back: Send does that before the next one goes out, also
        /// where the server had deleted it (404), and where the passage is still gone. A second one was posted beside it.
        @Test(arguments: [(true, 200), (true, 404), (false, 200)])
        func aCommentLeftWithoutItsPassageIsTakenBackBeforeTheNext(engineEnds: Bool, answer: Int) async throws {
            let page = try await EditedPage(signedIn: sessionOnA())
            defer { page.close() }
            let sheet = try await page.open(.comment)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                if engineEnds { page.engineEnds() } else { page.engine.sendDocument(EditedPage.document(with: "Hallo ")) }
                StubURLProtocol.offline.withLock { $0 = true }
            } }
            try await page.press(Kind.comment.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.posted == ["create", "delete"] && page.isOn(Kind.comment.button, in: sheet) })

            StubURLProtocol.offline.withLock { $0 = false }
            if engineEnds { await page.engineIsBack(with: EditedPage.document) }
            let body = StubURLProtocol.body.withLock { $0 }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/delete" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                StubURLProtocol.status.withLock { $0 = answer }
                if answer == 404 { StubURLProtocol.body.withLock { $0 = #"{"statusCode": 404, "message": "No"}"# } }
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                    StubURLProtocol.status.withLock { $0 = 200 }
                    StubURLProtocol.body.withLock { $0 = body }
                } }
            } }
            try await page.press(Kind.comment.button, in: sheet)
            if engineEnds {
                #expect(await until(timeout: .seconds(10)) { page.wrote(.comment) })
                #expect(page.posted == ["create", "delete", "delete", "create"])
            } else {
                #expect(await until(timeout: .seconds(10)) { page.saysRefused(in: sheet) }, "nothing says so")
                #expect(page.posted == ["create", "delete", "delete"])
            }
        }

        /// Also from another window with the page, and after Cancel: the comment left without its passage was known only to
        /// the sheet it was sent from.
        @Test func aCommentLeftWithoutItsPassageIsTakenBackFromAnotherWindow() async throws {
            let session = try await sessionOnA()
            let page = try await EditedPage(signedIn: session)
            defer { page.close() }
            let sheet = try await page.open(.comment)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/comments/create" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                page.engine.sendDocument(EditedPage.document(with: "Hallo "))
                StubURLProtocol.offline.withLock { $0 = true }
            } }
            try await page.press(Kind.comment.button, in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.posted == ["create", "delete"] && page.isOn(Kind.comment.button, in: sheet) })
            StubURLProtocol.offline.withLock { $0 = false }
            try await page.press(String(localized: "Cancel"), in: sheet)
            #expect(await until(timeout: .seconds(10)) { page.host.presentedViewController == nil })

            let other = try await EditedPage(signedIn: session, sharing: page.comments)
            defer { other.close() }
            try await other.press(Kind.comment.button, in: other.open(.comment))
            #expect(await until(timeout: .seconds(10)) { other.wrote(.comment) })
            #expect(other.posted == ["delete", "create"])
        }
    }
}

/// A page with its editor, its selection and its sheets, as `PageView` puts them together, over the fake engine: the line
/// "b" is being edited, its second word selected.
@MainActor private final class EditedPage {
    static let document = document(with: "Hallo Welt")

    let engine = FakeDocumentEngine(document: document)
    let model: DocumentModel
    let comments: PageComments
    let host: UIViewController
    private let session: AppSession
    private let window: UIWindow

    static func document(with text: String) -> PMNode {
        PMNode(type: "doc", content: [line("a", "Eins"), line("b", text)])
    }

    private static func line(_ id: String, _ text: String) -> PMNode {
        PMNode(type: "paragraph", attrs: ["id": .string(id)], content: [PMNode(type: "text", text: text)])
    }

    /// `comments`: another window's, for the page open in both.
    init(signedIn session: AppSession, sharing comments: PageComments? = nil) async throws {
        self.session = session
        // Its own in each test: what one typed is kept for its page, and would show in the next one's sheet.
        let id = comments?.pageId ?? "p-\(UUID().uuidString)"
        let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id": "\#(id)"}"#.utf8))
        model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
        engine.sendDocument()
        let line = Self.document.children[1]
        model.activate(NodeRef(path: [1], node: line), node: line)
        self.comments = comments ?? PageComments(pageId: id, session: session)
        await self.comments.restoreDraft()
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        host = UIHostingController(rootView: Content(model: model, comments: self.comments).environment(session))
        window.rootViewController = host
        window.makeKeyAndVisible()
        await until(timeout: .seconds(20)) { [model] in model.editorTextView?.isFirstResponder == true && model.cursorRequest == nil }
        let text = model.activeText
        model.activeSelection = AttributedTextSelection(range: text.characters.index(text.startIndex, offsetBy: 6)..<text.endIndex)
        StubURLProtocol.requests.withLock { $0 = [] }
        StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "c1", "pageId": "p1", "type": "inline"}}"# }
    }

    func close() {
        host.dismiss(animated: false)
        window.isHidden = true
        comments.inlineDraft = ""
        StubURLProtocol.body.withLock { $0 = nil }
    }

    private struct Content: View {
        @Bindable var model: DocumentModel
        let comments: PageComments

        var body: some View {
            ScrollView {
                DocumentBody(model: model)
                    .overlay(alignment: .topLeading) { PageEditor(model: model) }
                    .overlay { PageSelectionLayer(model: model) }
                    .coordinateSpace(.named(DocumentModel.documentSpace))
            }
            .linkSheet(isPresented: $model.editsComment) { InlineCommentSheet(model: model, comments: comments) }
            .linkSheet(isPresented: $model.editsLink) { LinkSheet(model: model) }
            .linkSheet(item: $model.editorSheet, onDismiss: { model.editorSheetDismissed() }) { EditorSheetView(model: model, sheet: $0) }
        }
    }

    /// Opens the sheet and types into it.
    func open(_ kind: AppSessionRaceTests.EditorSheets.Kind) async throws -> UIViewController {
        let ref = try #require(model.active?.ref)
        switch kind {
        case .status: model.editorSheet = .status(.insert(offset: 5), text: "", color: "gray")
        case .inlineFormula: model.editorSheet = .mathInline(.insert(offset: 5), latex: "")
        case .formula: model.editorSheet = .mathBlock(.insert(.afterTopLevel(ref)), latex: "")
        case .embed: model.editorSheet = .embed(.insert(.afterTopLevel(ref)), provider: .youtube, link: "")
        case .link: model.editsLink = true
        case .comment: model.editsComment = true
        case .selectionLink, .selectionComment:
            engine.editsRange = { _ in .done(from: EngineCursor(path: [1], offset: 6), to: EngineCursor(path: [1], offset: 10)) }
            model.startBlockRange(from: 6, to: 10)
            model.selectionTakesOver()
            if kind.isComment { model.editsComment = true } else { model.editsLink = true }
        }
        await until(timeout: .seconds(20)) { [self] in
            guard let sheet = host.presentedViewController else { return false }
            return field(in: sheet.view) != nil
        }
        let sheet = try #require(host.presentedViewController)
        let field = try #require(field(in: sheet.view))
        field.becomeFirstResponder()
        field.insertText(kind.typed)
        return sheet
    }

    /// As the web engine does: its web process ended, it holds nothing and takes nothing.
    func engineEnds() {
        engine.status = .idle
        engine.document = nil
        engine.savesUnavailable = true
        engine.onTerminated?()
    }

    /// The page opens it again by itself, and it sends its first document.
    func engineIsBack(with document: PMNode) async {
        await until { [engine] in !engine.opened.isEmpty }
        engine.savesUnavailable = false
        engine.status = .synced
        engine.sendDocument(document)
    }

    func press(_ label: String, in sheet: UIViewController) async throws {
        await until(timeout: .seconds(10)) { [self] in isOn(label, in: sheet) }
        let button = try #require(button(in: sheet.view, labeled: label))
        #expect(!button.accessibilityTraits.contains(.notEnabled), "“\(label)” stays off")
        _ = button.accessibilityActivate()
    }

    func isOn(_ label: String, in sheet: UIViewController) -> Bool {
        guard let button = button(in: sheet.view, labeled: label) else { return false }
        return !button.accessibilityTraits.contains(.notEnabled)
    }

    /// In the comment sheet itself, elsewhere in an alert over the sheet.
    func saysRefused(in sheet: UIViewController) -> Bool {
        let message = String(localized: "The change could not be applied.")
        return (sheet.presentedViewController as? UIAlertController)?.title == message || labels(in: sheet.view).contains(message)
    }

    func dismissAlert(of sheet: UIViewController) async {
        sheet.presentedViewController?.dismiss(animated: false)
        await until(timeout: .seconds(10)) { sheet.presentedViewController == nil }
    }

    /// What went to the server's comments, but for reading them.
    var posted: [String] {
        StubURLProtocol.requests.withLock { $0 }.compactMap { $0.split(separator: "/api/comments/").last.map(String.init) }.filter { ["create", "delete"].contains($0) }
    }

    /// Whether what the sheet makes reached the engine: in the line "b", on the selection, or as a block of its own.
    func wrote(_ kind: AppSessionRaceTests.EditorSheets.Kind) -> Bool {
        func holds(_ type: String) -> Bool {
            engine.saved.contains { line in
                line.string("id") == "b" && line.children.contains { $0.type == type || $0.marks?.contains { $0.type == type } == true }
            }
        }
        func marksSelection(_ type: String) -> Bool {
            engine.rangeEdits.contains { if case .setMark(type, _) = $0.edit { true } else { false } }
        }
        return switch kind {
        case .status: holds("status")
        case .inlineFormula: holds("mathInline")
        case .formula: engine.inserted.contains { $0.node.type == "mathBlock" }
        case .embed: engine.inserted.contains { $0.node.type == "embed" }
        case .link: holds("link")
        case .comment: holds("comment")
        case .selectionLink: marksSelection("link")
        case .selectionComment: marksSelection("comment")
        }
    }

    func text(in sheet: UIViewController) -> String? {
        switch field(in: sheet.view) {
        case let field as UITextField: field.text
        case let view as UITextView: view.text
        default: nil
        }
    }

    /// The first text field of the sheet.
    private func field(in view: UIView) -> (UIView & UIKeyInput)? {
        view.layoutIfNeeded()
        if view is UITextField || view is UITextView { return view as? (UIView & UIKeyInput) }
        return view.subviews.lazy.compactMap { [self] in field(in: $0) }.first
    }

    private func children(of element: NSObject) -> [NSObject] {
        element.accessibilityElements as? [NSObject] ?? (element as? UIView)?.subviews ?? []
    }

    private func button(in element: NSObject, labeled label: String) -> NSObject? {
        if element.accessibilityLabel == label, element.accessibilityTraits.contains(.button) { return element }
        return children(of: element).lazy.compactMap { [self] in button(in: $0, labeled: label) }.first
    }

    private func labels(in element: NSObject) -> [String] {
        [element.accessibilityLabel].compactMap(\.self) + children(of: element).flatMap { labels(in: $0) }
    }
}
