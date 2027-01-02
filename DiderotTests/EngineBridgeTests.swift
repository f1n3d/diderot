import SwiftUI
import Testing
import WebKit
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    /// The app's calls reach the bundled engine (Diderot/Resources/Engine/engine.js) as `WebDocumentEngine` makes them, in
    /// a web page as in the app, and the answers read. A renamed operation or argument on either side, or another shape
    /// of answer, makes a call "unavailable": that passed CI, as only the local UI tests reached the engine, and broke
    /// every Return (code review V52). A collab server in the page (`StandInCollab`) serves an empty page; what the
    /// operations do to a document is Engine/tools' to check.
    @Suite struct EngineBridge: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// Every operation once, on one engine page: on GitHub's runners a page's web process took up to 70 s to launch.
        /// First, with `holdsChanges` (a server whose edits take a page's verification back), nothing of the page's own
        /// reaches the server before the app releases the connect: the engine says it holds, a change waits, and the
        /// release sends it. Engine/tools/connection-check.ts checks the connection's part on its own.
        @MainActor @Test(.timeLimit(.minutes(3))) func everyOperationReachesTheEngine() async throws {
            try await withEngine(holds: true) { engine, seen in
                try #require(await until { engine.status == .synced }, "The engine didn't sync: \(engine.status)")
                let hold = try #require(seen.held.first, "The engine didn't say it holds")
                #expect(hold.connect == 1)
                #expect(await engine.insertBlocks([paragraph("h", "Gehalten")], relativeTo: nil, position: .after) == .applied)
                try await Task.sleep(for: .milliseconds(300))
                #expect(await changesReceived(by: engine) == 0, "a change went out before the release")
                await engine.release(hold)
                #expect(await until { await changesReceived(by: engine) > 0 }, "the release sent nothing")
                reached("held changes released")
                try await exercise(engine, seen: seen)
            }
        }

        /// What the server hasn't confirmed is kept with the document it makes, both from one answer of the engine: the
        /// save asked for the document again, which the app decoded on the main actor only to store it again, every 2 s
        /// while someone typed offline. The changes, more than one slice of the engine's base64 (`base64` in
        /// Engine/src/engine.ts), come back whole on the next open.
        @MainActor @Test(.timeLimit(.minutes(3))) func unsentChangesKeepTheirDocumentFromOneAnswer() async throws {
            let session = try await sessionOnA()
            let store = try #require(session.ready?.unsentChanges)
            let pageId = "bridge-\(UUID().uuidString)"
            // About 72 KB, with a letter UTF-8 writes in two bytes.
            let long = String(repeating: "Nicht bestätigt. ", count: 4000)
            try await withEngine(session: session, pageId: pageId) { engine, _ in
                try #require(await until { engine.status == .synced }, "The engine didn't sync: \(engine.status)")
                #expect(await engine.insertBlocks([paragraph("u", long)], relativeTo: nil, position: .after) == .applied)
                try #require(await until { engine.unconfirmedChanges > 0 }, "The stand-in confirmed the change")
                // Counts the app's reads of the document from here on.
                _ = try await engine.webPage?.callJavaScript("""
                    const engine = window.DocmostEngine, read = engine.currentDocument;
                    window.documentReads = 0;
                    engine.currentDocument = function () { window.documentReads++; return read.call(this); };
                    """)
                await engine.saveUnsentChanges()
                let reads = try await engine.webPage?.callJavaScript("return window.documentReads;") as? Int
                #expect(reads == 0, "the save asked for the document again")
                let kept = try await store.read(PMNode.self, key: CacheKey.unsentDocument(pageId))
                let shown = await engine.currentDocument()
                #expect(kept != nil && kept == shown, "the document of the unsent changes wasn't kept")

                // Closed and opened again, the engine has the changes it kept. An open that throws (changes it can't
                // read) is recorded here: `withEngine` records only failed checks.
                await engine.close()
                StubURLProtocol.body.withLock { $0 = #"{"data": {"token": "collab"}}"# }
                defer { StubURLProtocol.body.withLock { $0 = nil } }
                do {
                    try await engine.open(pageId: pageId)
                } catch {
                    Issue.record(error, "The engine didn't open again with the changes it kept")
                    return
                }
                try #require(await until { engine.status == .synced }, "The engine didn't sync again: \(engine.status)")
                let (_, path) = try await find("u", in: engine)
                #expect(await block(at: path, in: engine)?.plainText == long, "the kept changes didn't come back whole")
            }
        }

        /// Unsent changes the app can't read just then (a disk error) stay for the next open: the page opened without them,
        /// and its close removed them as confirmed.
        @MainActor @Test(.timeLimit(.minutes(3))) func unreadableUnsentChangesStay() async throws {
            let session = try await sessionOnA()
            defer { UnsentChanges.removeAll(server: a) }
            let store = try #require(session.ready?.unsentChanges)
            let pageId = "bridge-\(UUID().uuidString)", key = CacheKey.unsentChanges(pageId), kept = Data([1, 2, 3])
            try await store.writeData(kept, key: key)
            let file = store.directory.appending(path: "\(UnsentStore.name(for: key)).bin").path
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file)
            let engine = WebDocumentEngine(session: session, pageScripts: [StandInCollab.script])
            engine.startDeadline = .seconds(40)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"token": "collab"}}"# }
            defer { StubURLProtocol.body.withLock { $0 = nil } }

            await #expect(throws: APIError.self) { try await engine.open(pageId: pageId) }
            if engine.webPage != nil { await until(timeout: .seconds(20)) { engine.status == .synced } }
            await engine.close()
            try #require(FileManager.default.fileExists(atPath: file), "the changes are gone")
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
            #expect(try await store.readData(key: key) == kept)
            await removeCaches()
        }

        /// A block the app doesn't know, added elsewhere while the page is open (a newer Docmost's web client): the
        /// engine deleted it for everyone. It stops instead and writes nothing, and the app opens the page again.
        @MainActor @Test(.timeLimit(.minutes(3))) func contentFromElsewhereThatDoesntFitStays() async throws {
            try await withEngine { engine, seen in
                try #require(await until { engine.status == .synced }, "The engine didn't sync: \(engine.status)")
                // Yjs updates: a paragraph "Eins", and a `futureBlock` after it.
                _ = try await send("AQQBAAcBB2RlZmF1bHQDCXBhcmFncmFwaAcAAQAGBAABAQRFaW5zKAABAAJpZAF3AXAA", to: engine)
                _ = try await find("p", in: engine)
                #expect(seen.failures.isEmpty)
                #expect(try await send("AQEBB4cBAAMLZnV0dXJlQmxvY2sA", to: engine) == 0, "the engine wrote to the page")
                let documents = seen.documents
                #expect(await until { seen.failures == [.contentStoppedFitting] }, "the engine went on: \(seen.failures)")
                #expect(seen.documents == documents, "the page without the block reached the app")
            }
        }

        /// A line with inline code made bold, then typed on. Inline code takes no other format: the engine refused the line,
        /// and once another line was edited, all that was typed since was gone. The text stays, and the code stays code.
        @MainActor @Test(.timeLimit(.minutes(3))) func aLineWithCodeMadeBoldKeepsItsText() async throws {
            try await withPage(makeCodeBold)
        }

        /// Inline code typed inside a commented passage: it takes the comment with it, which code can't have. The text stays,
        /// and the comment around the code.
        @MainActor @Test(.timeLimit(.minutes(3))) func codeTypedInACommentKeepsItsText() async throws {
            try await withPage { model, engine in
                let comment = PMMark(type: "comment", attrs: ["commentId": "c", "resolved": false])
                let line = PMNode(type: "paragraph", attrs: ["id": "l"], content: [PMNode(type: "text", marks: [comment], text: "run now")])
                #expect(await engine.insertBlocks([line], relativeTo: nil, position: .after) == .applied)
                try await edit("l", in: model)
                model.activeSelection = AttributedTextSelection(insertionPoint: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
                model.toggleInlineCode()
                // As the editor types it (`MarkInTheEditorTests`): with what the cursor's text has.
                let typed = AttributedString("npm ", attributes: model.activeSelection.typingAttributes(in: model.activeText))
                #expect(typed.runs.first?.docmost.comment == "c")
                model.activeText.insert(typed, at: model.activeText.characters.index(model.activeText.startIndex, offsetBy: 4))
                model.activeTextChanged()
                await model.flush()
                #expect(model.errorMessage == nil)
                let saved = await engine.currentDocument()?.children.first { $0.string("id") == "l" }
                #expect(saved?.children.map { $0.text } == ["run ", "npm ", "now"])
                #expect(saved?.children.map { $0.marks?.map(\.type) ?? [] } == [["comment"], ["code"], ["comment"]])
            }
        }

        /// A cut from behind a footnote's number on into the next line takes what was selected. The engine counted the number 2
        /// where the app counts 1: it deleted a letter more than was copied, and that letter was gone.
        @MainActor @Test(.timeLimit(.minutes(3))) func aCutBesideAFootnoteTakesWhatWasSelected() async throws {
            try await withPage { model, engine in
                let number = PMNode(type: "footnoteReference", attrs: ["data-id": "f"])
                let line = PMNode(type: "paragraph", attrs: ["id": "l"], content: [text("ab"), number, text("cdef")])
                #expect(await engine.insertBlocks([line, paragraph("n", "next line")], relativeTo: nil, position: .after) == .applied)
                let view = PageSelectionView(model: model)
                model.selectionView = view
                model.selectBlocks(from: try await end("l", 5, in: model), to: try await end("n", 4, in: model))
                view.cut(nil)
                #expect(BlockClipboard.copied?.blocks.map(\.plainText) == ["ef", "next"])
                let left = { @MainActor in await engine.currentDocument()?.children.first { $0.string("id") == "l" }?.children.compactMap(\.text) }
                #expect(await until(timeout: .seconds(5)) { await left() == ["ab", "cd line"] }, "the cut took other text than it copied")
            }
        }

        /// A page with the bundled engine behind it, closed again however `body` ends.
        @MainActor private func withPage(_ body: (DocumentModel, WebDocumentEngine) async throws -> Void) async throws {
            let session = try await sessionOnA()
            defer { UnsentChanges.removeAll(server: a) }
            let engine = WebDocumentEngine(session: session, pageScripts: [StandInCollab.script])
            engine.startDeadline = .seconds(40)
            let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id":"bridge-\#(UUID().uuidString)"}"#.utf8))
            let model = DocumentModel(page: page, initialDocument: nil, engine: engine, readOnlyReason: nil)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"token": "collab"}}"# }
            defer { StubURLProtocol.body.withLock { $0 = nil } }
            model.resume()
            #expect(await until { model.isEditable && engine.status == .synced }, "The engine didn't sync: \(engine.status)")
            // However the checks end (a failed `#require` has recorded its issue), the engine closes and the caches go.
            try? await body(model, engine)
            await model.suspend().value
            await removeCaches()
        }

        @MainActor private func makeCodeBold(_ model: DocumentModel, _ engine: WebDocumentEngine) async throws {
            let line = PMNode(type: "paragraph", attrs: ["id": "l"], content: [
                text("run "), PMNode(type: "text", marks: [PMMark(type: "code")], text: "npm"), text(" now"),
            ])
            #expect(await engine.insertBlocks([line, paragraph("n", "Danach")], relativeTo: nil, position: .after) == .applied)
            try await edit("l", in: model)
            let code = { @MainActor in model.activeText.runs.first { EditorText.isCode($0.attributes) } }
            // As ⌘B does it: only the fonts, on the code too. The toolbar's Bold leaves the code out.
            model.activeSelection = AttributedTextSelection(range: model.activeText.startIndex..<model.activeText.endIndex)
            EditorText.transformRuns(of: &model.activeText, in: &model.activeSelection) {
                $0.font = ($0.font ?? .body).bold()
                $0.inlinePresentationIntent = nil
            }
            model.activeTextChanged()
            await model.flush()
            #expect(model.errorMessage == nil)
            // The editor takes the engine's version: the code isn't bold there either, and the selection stays.
            #expect(await until(timeout: .seconds(5)) { code()?.inlinePresentationIntent == .code }, "the code stays bold in the editor")
            if case .ranges(let ranges) = model.activeSelection.indices(in: model.activeText) {
                #expect(String(model.activeText[ranges].characters) == "run npm now")
            } else {
                Issue.record("the selection is gone")
            }
            model.activeText.append(AttributedString(", please"))
            model.activeTextChanged()
            try await edit("n", in: model)
            let saved = { @MainActor in await engine.currentDocument()?.children.first { $0.string("id") == "l" } }
            #expect(await until(timeout: .seconds(5)) { await saved()?.plainText == "run npm now, please" }, "what was typed is gone")
            #expect(await saved()?.children.map { $0.marks?.map(\.type) ?? [] } == [["bold"], ["code"], ["bold"], []])
            #expect(model.errorMessage == nil)
        }

        /// The engine sends a changed page in the form `PageDecoder` knows, and a read brings it in the same words: decoded
        /// once. The event comes first here, as one decoded another way wouldn't count.
        @MainActor @Test(.timeLimit(.minutes(3))) func aPageSentAndReadIsDecodedOnce() async throws {
            try await withEngine { engine, _ in
                try #require(await until { engine.status == .synced }, "The engine didn't sync: \(engine.status)")
                #expect(await engine.insertBlocks([paragraph("p", "Eins")], relativeTo: nil, position: .after) == .applied)
                _ = try await find("p", in: engine)
                try await Task.sleep(for: .milliseconds(500))
                let decoded = engine.pages.count
                #expect(await engine.insertBlocks([paragraph("q", "Zwei")], relativeTo: nil, position: .after) == .applied)
                #expect(await until(timeout: .seconds(10)) { engine.pages.count == decoded + 1 }, "the event wasn't decoded there")
                _ = try await find("q", in: engine)
                #expect(engine.pages.count == decoded + 1)
            }
        }

        @MainActor private func edit(_ id: String, in model: DocumentModel) async throws {
            try #require(await until { model.document.children.contains { $0.string("id") == id } })
            let index = try #require(model.document.children.firstIndex { $0.string("id") == id })
            model.activate(NodeRef(path: [index], node: model.document.children[index]), node: model.document.children[index])
        }

        /// An end of a selection in the top-level block with this id, `offset` into its text as the app counts.
        @MainActor private func end(_ id: String, _ offset: Int, in model: DocumentModel) async throws -> BlockRange.End {
            try #require(await until { model.document.children.contains { $0.string("id") == id } })
            let index = try #require(model.document.children.firstIndex { $0.string("id") == id })
            return .init(ref: NodeRef(path: [index], node: model.document.children[index]), offset: offset)
        }

        /// An update from another client, as the stand-in collab server passes it on; returns how many changes the engine
        /// sent in answer to it.
        @MainActor private func send(_ update: String, to engine: WebDocumentEngine) async throws -> Int? {
            try await engine.webPage?.callJavaScript("return window.standInUpdate(update);", arguments: ["update": update]) as? Int
        }

        /// The page's changes the stand-in collab server got (`StandInCollab`): updates, and sync answers with content.
        @MainActor private func changesReceived(by engine: WebDocumentEngine) async -> Int {
            ((try? await engine.webPage?.callJavaScript("return window.standInChanges ?? 0;")) as? Int) ?? -1
        }

        /// An engine on a page of the stand-in collab server for `body`, closed again however that ends; `holds`: its
        /// changes wait for `release` (`holdsChanges`). In `session` if given, else in a new one on a.
        @MainActor private func withEngine(holds: Bool = false, session: AppSession? = nil, pageId: String = "bridge-\(UUID().uuidString)",
                                           _ body: (WebDocumentEngine, Seen) async throws -> Void) async throws {
            reached("its start")
            let session = if let session { session } else { try await sessionOnA() }
            defer { UnsentChanges.removeAll(server: a) }
            let engine = WebDocumentEngine(session: session, pageScripts: [StandInCollab.script])
            engine.holdsChanges = holds
            let seen = Seen()
            engine.onDocument = { _ in seen.documents += 1 }
            engine.onUnsentChangesKept = { seen.kept.append($0) }
            engine.onHeld = { seen.held.append($0) }
            engine.onFailure = { seen.failures.append($0) }
            // On GitHub's runners the engine's page didn't always start within the app's 15 s: its web process alone
            // took up to 20 s to launch. So the test waits 40 s. A page that still hasn't started is dropped, and the
            // second attempt opens the engine on a new one: there, a new page started where a stuck one never did. No
            // plain page loads first any more to start WebKit's processes: that load had no deadline, and where the
            // processes took 25 to 47 s to launch it never ended, so the test ran into its time limit.
            engine.startDeadline = .seconds(40)
            do {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"token": "collab"}}"# }
                defer { StubURLProtocol.body.withLock { $0 = nil } }
                for attempt in 1...2 {
                    reached("open attempt \(attempt)")
                    do {
                        try await engine.open(pageId: pageId)
                        break
                    } catch {
                        reached("open attempt \(attempt) failed: \(error)")
                        if attempt == 2 { throw error }
                    }
                }
            }
            reached("the engine opened")
            // However the checks end (a failed `#require` has recorded its issue), the engine closes and the caches go.
            try? await body(engine, seen)
            await engine.close()
            #expect(engine.status == .idle)
            await removeCaches()
        }

        /// Each operation once, through the Swift API.
        @MainActor private func exercise(_ engine: WebDocumentEngine, seen: Seen) async throws {
            try #require(await until { engine.status == .synced }, "The engine didn't sync: \(engine.status)")

            reached("synced")
            // Blocks, Return, Backspace.
            #expect(await engine.insertBlocks([paragraph("a", "Eins"), paragraph("b", "Zwei")], relativeTo: nil, position: .after) == .applied)
            let (a, aPath) = try await find("a", in: engine)
            guard case .moved(let line) = await engine.enter(a, keeping: paragraph("a", "Ei"), after: [text("ns")],
                                                             base: paragraph("a", "Eins")) else {
                Issue.record("Return didn't reach the engine")
                return
            }
            let next = try #require(await block(at: line.path, in: engine))
            let lineTarget = BlockTarget.path(line.path, type: "paragraph")
            #expect(await engine.backspacePlans(lineTarget)?.text == .join(aPath))
            #expect(await engine.backspace(lineTarget, holding: next, base: next, marked: nil) == .done(.join(aPath), cursor: EngineCursor(path: aPath, offset: 2)))

            reached("blocks, Return and Backspace done")
            // Conversions.
            #expect(await engine.conversions(a)?.contains("heading2") == true)
            guard case .moved = await engine.convert(a, to: "heading2") else {
                Issue.record("A conversion didn't reach the engine")
                return
            }
            let (heading, _) = try await find("a", in: engine)

            reached("conversions done")
            // Moving, replacing, placing.
            let (zweiBefore, _) = try await find("b", in: engine)
            #expect(await engine.moveBlock(zweiBefore, to: heading, position: .before) == .applied)
            let (b, bPath) = try await find("b", in: engine)
            let bBlock = try #require(await block(at: bPath, in: engine))
            #expect(await engine.replaceBlock(b, with: paragraph("b", "Zwei!"), base: bBlock, expected: nil) == .applied)
            let (replaced, _) = try await find("b", in: engine)
            let placed = await engine.placeBlocks([paragraph("c", "Drei")], at: replaced, position: .after, expected: nil)
            #expect(placed.result == .applied && placed.path == [bPath[0] + 1])
            let (c, cPath) = try await find("c", in: engine)
            #expect(await engine.fits(BlockPlace(target: c, position: .after), candidates: [[paragraph(nil, "x")]]) == [true])
            let drei = try #require(await block(at: cPath, in: engine))
            guard case .moved = await engine.enterLines(c, keeping: drei, lines: [[text("L1")], [text("L2")]], base: drei) else {
                Issue.record("Pasted lines didn't reach the engine")
                return
            }
            let (zwei, zweiPath) = try await find("b", in: engine)
            let zweiBlock = try #require(await block(at: zweiPath, in: engine))
            #expect(await engine.replaceBlock(zwei, withNodes: [paragraph("b", "B1"), paragraph("b2", "B2")], expected: zweiBlock) == .applied)
            let (dreiNow, _) = try await find("c", in: engine)
            #expect(await engine.deleteBlock(dreiNow) == .applied)

            reached("moving, replacing and placing done")
            // A table, columns and a list.
            let table = PMNode(type: "table", content: [PMNode(type: "tableRow", content: [cell("1"), cell("2")])])
            let tablePath = try #require(await engine.placeBlocks([table], at: nil, position: .after, expected: nil).path)
            let tableTarget = BlockTarget.path(tablePath, type: "table")
            #expect(await engine.tableCommandsThatApply(tableTarget, cell: [0, 0], commands: [["name": "addRowAfter"], ["name": "mergeDown"]]) == [true, false])
            // A redo right after an undo is applied, also when the step undone began in a longer page than the undo
            // leaves. Here that step is the table's new row, on its own after a pause: Yjs joins changes less than half a
            // second apart into one history step. The table command leaves the editor's selection in the new row; the
            // binding kept it from the undo for the page's next change and threw resolving it in the page without that
            // row ("Position 43 out of range"), so the redo counted as refused. This test failed that way on GitHub's
            // runners whenever the engine took more than half a second there (November 10 and 11, 2026).
            try await Task.sleep(for: .milliseconds(650))
            let command = await engine.tableCommand(tableTarget, cell: [0, 0], command: ["name": "addRowAfter"])
            #expect(command.result == .applied && command.focus != nil)
            #expect(await block(at: tablePath, in: engine)?.children.count == 2, "the table got no second row")
            #expect(await engine.undo() == .applied)
            #expect(await block(at: tablePath, in: engine)?.children.count == 1, "the undo left the new row")
            #expect(await engine.redo() == .applied)
            #expect(await block(at: tablePath, in: engine)?.children.count == 2, "the redo didn't bring the row back")
            let columns = PMNode(type: "columns", attrs: ["layout": "two_equal"], content: [column("x1"), column("x2")])
            let columnsPath = try #require(await engine.placeBlocks([columns], at: nil, position: .after, expected: nil).path)
            #expect(await engine.setColumnCount(.path(columnsPath, type: "columns"), count: 3) == .applied)
            #expect(await engine.setAttributes(.path(columnsPath, type: "columns"), attributes: ["layout": "three_left_wide"]) == .applied)
            // Columns go by a line in them, as with the bar's trash.
            let goingPath = try #require(await engine.placeBlocks([PMNode(type: "columns", content: [column("g1"), column("g2")])], at: nil,
                                                                  position: .after, expected: nil).path)
            #expect(await engine.deleteBlock(.path(goingPath + [0, 0], type: "paragraph"), around: "columns") == .applied)
            #expect(await block(at: goingPath, in: engine)?.type != "columns", "the columns around the line stayed")
            // Two bullet lists next to each other join, as on the web: placed together, they are one list.
            func list(_ items: [String]) -> PMNode {
                PMNode(type: "bulletList", content: items.map { PMNode(type: "listItem", content: [paragraph($0, $0)]) })
            }
            let listPath = try #require(await engine.placeBlocks([list(["i1"]), list(["i2", "i3"])], at: nil, position: .after, expected: nil).path)
            #expect(await block(at: listPath, in: engine)?.children.map(\.plainText) == ["i1", "i2", "i3"], "the lists didn't join")

            // A list item goes a level in and out again, as Tab and Shift-Tab on the web; a list's first item can't go in.
            let third = BlockTarget.id("i3", path: listPath + [2, 0])
            #expect(await engine.itemLevels(.id("i1", path: listPath + [0, 0])) == ItemLevels(indent: false, outdent: true))
            #expect(await engine.itemLevels(third) == ItemLevels(indent: true, outdent: true))
            #expect(await engine.moveItemLevel(third, inward: true) == .applied)
            #expect(await block(at: listPath + [1, 1, 0, 0], in: engine)?.plainText == "i3", "the item wasn't nested")
            #expect(await engine.moveItemLevel(.id("i3", path: listPath + [1, 1, 0, 0]), inward: false) == .applied)
            #expect(await block(at: listPath, in: engine)?.children.map(\.plainText) == ["i1", "i2", "i3"])

            // "Delete" on an item's only line takes the item along; Backspace turns an empty code block into a paragraph.
            #expect(await engine.deleteBlock(.path(listPath + [0, 0], type: "paragraph")) == .applied)
            #expect(await block(at: listPath, in: engine)?.children.map(\.plainText) == ["i2", "i3"], "the emptied item stayed")

            // A list put after a list of its kind joins it, and `inside` finds its first line where it is then.
            let more = PMNode(type: "bulletList", content: [PMNode(type: "listItem", content: [paragraph("i4", "i4")])])
            let joined = await engine.placeBlocks([more], at: .path(listPath, type: "bulletList"), position: .after, expected: nil, inside: [0, 0])
            #expect(joined.result == .applied && joined.path == listPath + [2, 0], "the new list's line isn't where the engine says: \(String(describing: joined.path))")
            #expect(await block(at: listPath, in: engine)?.children.map(\.plainText) == ["i2", "i3", "i4"])
            let codePath = try #require(await engine.placeBlocks([PMNode(type: "codeBlock")], at: nil, position: .after, expected: nil).path)
            let codeTarget = BlockTarget.path(codePath, type: "codeBlock")
            #expect(await engine.backspacePlans(codeTarget) == BackspacePlans(empty: .plain, text: .nothing))
            #expect(await engine.backspace(codeTarget, holding: PMNode(type: "codeBlock"), base: nil, marked: nil)
                    == .done(.plain, cursor: EngineCursor(path: codePath, offset: 0)))
            #expect(await block(at: codePath, in: engine)?.type == "paragraph")
            // In an empty line after a divider, Backspace marks it first, and the next, naming it, removes it.
            let rulePath = try #require(await engine.placeBlocks([PMNode(type: "horizontalRule"), paragraph("r", "")], at: nil, position: .after, expected: nil).path)
            let afterRule = BlockTarget.id("r", path: Array(rulePath.dropLast()) + [rulePath[rulePath.count - 1] + 1])
            #expect(await engine.backspacePlans(afterRule) == BackspacePlans(empty: .select(rulePath), text: .removeBefore(rulePath)))
            #expect(await engine.backspace(afterRule, holding: paragraph("r", ""), base: nil, marked: nil) == .done(.nothing, cursor: nil))
            #expect(await engine.backspace(afterRule, holding: paragraph("r", ""), base: nil, marked: rulePath)
                    == .done(.removeBefore(rulePath), cursor: EngineCursor(path: rulePath, offset: 0)))
            #expect(await block(at: rulePath, in: engine)?.string("id") == "r")

            reached("tables, columns and lists done")
            // A synced block, an embedded one and a comment's mark: each call's arguments find what they name.
            let source = PMNode(type: "transclusionSource", attrs: ["id": "s1"], content: [paragraph(nil, "Synchron")])
            let sourcePath = try #require(await engine.placeBlocks([source], at: nil, position: .after, expected: nil).path)
            #expect(await engine.unsync(.id("s1", path: sourcePath)) == .applied)
            #expect(await block(at: sourcePath, in: engine)?.type == "paragraph", "the synced block's content didn't stay")
            let embed = PMNode(type: "transclusionReference", attrs: ["sourcePageId": "page-s", "transclusionId": "s9"])
            let embedPath = try #require(await engine.placeBlocks([embed], at: nil, position: .after, expected: nil).path)
            #expect(await engine.replaceReference(at: embedPath, sourcePageId: "page-s", transclusionId: "s9", with: [paragraph(nil, "Kopie")]) == .applied)
            #expect(await block(at: embedPath, in: engine)?.plainText == "Kopie")
            let comment = PMMark(type: "comment", attrs: ["commentId": "c1", "resolved": false])
            let marked = PMNode(type: "paragraph", attrs: ["id": "m"], content: [PMNode(type: "text", marks: [comment], text: "markiert")])
            let markedPath = try #require(await engine.placeBlocks([marked], at: nil, position: .after, expected: nil).path)
            #expect(await engine.setCommentResolved("c1", resolved: true) == .applied)
            #expect(await block(at: markedPath, in: engine)?.children.first?.marks?.first?.attrs?["resolved"] == true, "the comment's mark isn't resolved")
            #expect(await engine.unsetComment("c1") == .applied)
            #expect(await block(at: markedPath, in: engine)?.children.first?.marks?.isEmpty ?? true, "the comment's mark stayed")

            reached("synced blocks, embeds and marks done")
            // History.
            #expect(await engine.undo() == .applied)
            #expect(await engine.redo() == .applied)

            reached("history done")
            // What the page shows, and what it keeps: the stand-in confirms nothing.
            let document = try #require(await engine.currentDocument())
            #expect(document.children.map(\.plainText).contains("B2"))
            #expect(await until { seen.documents > 0 && engine.unconfirmedChanges > 0 })
            await engine.saveUnsentChanges()
            #expect(seen.kept.count == 1 && seen.kept.first.map { $0 == nil } == true, "the unsent changes weren't kept")
        }

        /// What the engine reported through the page's callbacks.
        /// A line in the run's output for each part of the way: where a run stood that the time limit ended. On GitHub's
        /// runners `everyOperationReachesTheEngine` took over three minutes twice (November 10 and 15, 2026) where it
        /// takes under one, after web processes that took 25 and 70 s to launch, and nothing said what it waited for.
        /// With the test's name: both tests here start the same way. To the error output, which isn't held back until
        /// the process ends.
        private func reached(_ part: String) {
            FileHandle.standardError.write(Data("EngineBridge \(Test.current?.name ?? "?") reached: \(part)\n".utf8))
        }

        @MainActor private final class Seen {
            var documents = 0
            var kept: [(any Error)?] = []
            var held: [EngineHold] = []
            var failures: [EngineFailure] = []
        }

        private func paragraph(_ id: String?, _ text: String) -> PMNode {
            PMNode(type: "paragraph", attrs: id.map { ["id": .string($0)] }, content: text.isEmpty ? nil : [PMNode(type: "text", text: text)])
        }

        /// Inline text: what follows the cursor on Return, a pasted line.
        private func text(_ value: String) -> PMNode {
            PMNode(type: "text", text: value)
        }

        private func cell(_ text: String) -> PMNode {
            PMNode(type: "tableCell", content: [paragraph(nil, text)])
        }

        private func column(_ text: String) -> PMNode {
            PMNode(type: "column", content: [paragraph(nil, text)])
        }

        /// The top-level block with this id and its path, where the engine has it now.
        @MainActor private func find(_ id: String, in engine: WebDocumentEngine) async throws -> (BlockTarget, [Int]) {
            let document = try #require(await engine.currentDocument())
            let index = try #require(document.children.firstIndex { $0.string("id") == id }, "No block “\(id)”")
            return (.id(id, path: [index]), [index])
        }

        @MainActor private func block(at path: [Int], in engine: WebDocumentEngine) async -> PMNode? {
            var node = await engine.currentDocument()
            for index in path {
                guard let children = node?.children, children.indices.contains(index) else { return nil }
                node = children[index]
            }
            return node
        }
    }
}

/// A collab server in the engine's page: a WebSocket in its place that answers as Docmost's Hocuspocus server does for
/// an empty page (sign-in accepted, the sync step with an empty document and its own asking back, pings) and confirms
/// no change. It counts the page's changes it gets in `window.standInChanges`. After Engine/tools/connection-check.ts,
/// which checks the connection against the same stand-in.
enum StandInCollab {
    static let script = #"""
    (() => {
      // Hocuspocus messages in lib0's encoding: numbers in 7-bit groups, strings and byte arrays after their length.
      class Writer {
        constructor() { this.bytes = []; }
        uint(value) {
          while (value > 0x7f) { this.bytes.push(0x80 | (value & 0x7f)); value = Math.floor(value / 128); }
          this.bytes.push(value);
          return this;
        }
        array(value) { this.uint(value.length); this.bytes.push(...value); return this; }
        string(value) { return this.array(new TextEncoder().encode(value)); }
        done() { return Uint8Array.from(this.bytes); }
      }
      class Reader {
        constructor(bytes) { this.bytes = bytes; this.position = 0; }
        uint() {
          let value = 0;
          for (let factor = 1; ; factor *= 128) {
            if (this.position >= this.bytes.length) throw new Error("truncated message");
            const byte = this.bytes[this.position++];
            value += (byte & 0x7f) * factor;
            if (byte < 0x80) return value;
          }
        }
        array() {
          const length = this.uint();
          if (this.position + length > this.bytes.length) throw new Error("truncated message");
          this.position += length;
          return this.bytes.slice(this.position - length, this.position);
        }
        string() { return new TextDecoder().decode(this.array()); }
      }
      const sync = 0, auth = 2, ping = 9, authenticated = 2, syncStep1 = 0, syncStep2 = 1, syncUpdate = 2;
      // An empty Yjs document's update, and its state vector.
      const emptyDocument = Uint8Array.of(0, 0);
      const emptyStateVector = Uint8Array.of(0);
      class StandInSocket {
        constructor(url) {
          this.url = url;
          this.readyState = 0;
          this.binaryType = "arraybuffer";
          this.listeners = new Map();
          setTimeout(() => {
            this.readyState = 1;
            this.dispatch("open", {});
            this.pings = setInterval(() => this.answer(Uint8Array.of(ping)), 1000);
          }, 1);
        }
        addEventListener(type, listener) {
          if (!this.listeners.has(type)) this.listeners.set(type, new Set());
          this.listeners.get(type).add(listener);
        }
        removeEventListener(type, listener) { this.listeners.get(type)?.delete(listener); }
        send(data) {
          const bytes = Uint8Array.from(data instanceof ArrayBuffer ? new Uint8Array(data) : data);
          // A pong is the message type alone.
          if (bytes.length === 1) return;
          try {
            const message = new Reader(bytes);
            const name = message.string();
            const type = message.uint();
            window.standInUpdate = (update) => {
              const bytes = Uint8Array.from(atob(update), (letter) => letter.charCodeAt(0));
              const before = window.standInChanges ?? 0;
              this.dispatch("message", { data: new Writer().string(name).uint(sync).uint(syncUpdate).array(bytes).done().buffer });
              return (window.standInChanges ?? 0) - before;
            };
            if (type === auth) {
              this.answer(new Writer().string(name).uint(auth).uint(authenticated).string("read-write").done());
            } else if (type === sync) {
              const step = message.uint();
              if (step === syncStep1) {
                this.answer(new Writer().string(name).uint(sync).uint(syncStep2).array(emptyDocument).done());
                this.answer(new Writer().string(name).uint(sync).uint(syncStep1).array(emptyStateVector).done());
              } else if (step === syncUpdate || (step === syncStep2 && message.array().length > emptyDocument.length)) {
                window.standInChanges = (window.standInChanges ?? 0) + 1;
              }
            }
          } catch {
            // Not a message the server answers.
          }
        }
        close() {
          if (this.readyState === 3) return;
          this.readyState = 3;
          clearInterval(this.pings);
          setTimeout(() => this.dispatch("close", { code: 1000, reason: "" }), 1);
        }
        answer(message) {
          setTimeout(() => { if (this.readyState === 1) this.dispatch("message", { data: message.buffer }); }, 1);
        }
        dispatch(type, event) { for (const listener of [...(this.listeners.get(type) ?? [])]) listener(event); }
      }
      Object.assign(StandInSocket, { CONNECTING: 0, OPEN: 1, CLOSING: 2, CLOSED: 3 });
      window.WebSocket = StandInSocket;
    })();
    """#
}
