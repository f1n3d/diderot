import SwiftUI
import Synchronization
import Testing
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    /// Databases: a late or failed answer keeps the view, the card and its sheet; kept fields go out once the server answers.
    @Suite struct Databases: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// A database is read-only offline, as pages are. A save that fails keeps the field's text for the next try: the old
        /// value used to come back, the input gone.
        @Test func failedSaveKeepsTheTypedText() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            #expect(model.canEdit)
            model.isOffline = true
            #expect(model.readOnlyReason == .offline)
            model.isOffline = false

            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            StubURLProtocol.status.withLock { $0 = 200 }
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu")
            #expect(model.row(id: "r1")?.cells["p1"] == nil, "the row shows what the server has")
            #expect(model.toast == String(localized: "The change goes to the server once it can be reached."))
            #expect(try await keptCells(session).map(\.typed) == ["neu"])

            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "neu"}}}"# }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            #expect(model.row(id: "r1")?.cells["p1"] == .string("neu"))
            #expect(try await keptCells(session).isEmpty, "saved, it no longer waits")
            await removeCaches()
        }

        /// A failed people search throws instead of finding nobody (the picker said "No people found"), and a link to an entry
        /// that can't be loaded says why: it opened nothing without a word.
        @Test func failedDatabaseReadsSaySo() async throws {
            let (model, session) = try await editableBase()
            StubURLProtocol.offline.withLock { $0 = true }
            await #expect(throws: APIError.self) { try await model.suggestPeople("") }
            #expect(await !model.fetchRowIfNeeded("r9"))
            StubURLProtocol.offline.withLock { $0 = false }
            #expect(model.toast != nil)
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A typed input whose save failed waits on the device, like a page's title: the database opened again (also after
        /// the app ended) shows it, and it goes out with the next try that reaches the server. It used to live only in memory.
        /// Gone out while its database stayed open, it no longer shows once its row comes in again, not before: its field fell
        /// back to the older row's value. A field closed with it unchanged asks for the row and doesn't send it again: it
        /// overwrote what a colleague had changed since.
        @Test func keptInputGoesOutOnceTheServerAnswers() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            StubURLProtocol.status.withLock { $0 = 200 }

            let reopened = BaseModel(pageId: model.pageId, session: session)
            await reopened.load()
            #expect(reopened.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu")

            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "neu"}}}"# }
            #expect(await session.sendUnsentCells().isEmpty)
            #expect(StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/bases/rows/update"))
            #expect(try await keptCells(session).isEmpty)

            StubURLProtocol.requests.withLock { $0 = [] }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/bases/rows/update"))
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            #expect(model.row(id: "r1")?.cells["p1"] == .string("neu"))

            StubURLProtocol.body.withLock { $0 = nil }
            await reopened.load()
            #expect(reopened.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu", "no rows came")
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
                await reopened.loadRows()
                StubURLProtocol.status.withLock { $0 = 500 }
            } }
            await reopened.setCell(rowId: "r1", propertyId: "p2", to: .string("x"))
            StubURLProtocol.status.withLock { $0 = 200 }
            #expect(reopened.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu", "another field being saved shows the older row")
            await reopened.loadRows()
            #expect(reopened.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            await removeCaches()
        }

        /// Typed inputs are on the device while their requests are out, also one that waits behind another: they were kept
        /// only once a save had failed, and the app ending before that lost them.
        @Test(.timeLimit(.minutes(1))) func typedInputsAreKeptBeforeTheyAreSent() async throws {
            let (model, session) = try await editableBase()
            let (released, release) = AsyncStream<Void>.makeStream()
            defer {
                release.finish()
                UnsentChanges.removeAll(server: a)
            }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "eins", "p2": "zwei"}}}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { for await _ in released {} } }
            let first = Task { await model.setCell(rowId: "r1", propertyId: "p1", to: .string("eins"), typed: "eins") }
            let second = Task { await model.setCell(rowId: "r1", propertyId: "p2", to: .string("zwei"), typed: "zwei") }
            #expect(await until(timeout: .seconds(10)) { StubURLProtocol.beforeNextAnswer.withLock { $0 == nil } })
            var kept: [String] = []
            for _ in 0..<100 where kept.count < 2 {
                kept = try await keptCells(session).map(\.typed).sorted()
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(kept == ["eins", "zwei"])

            release.finish()
            await first.value
            await second.value
            #expect(try await keptCells(session).isEmpty, "saved, they no longer wait")
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            await removeCaches()
        }

        /// A field still being typed in as the app leaves the front, where the app switcher can end it, is on the device,
        /// and only there: the app's next run sends it. Back, or saved from the background, it is no longer held, and what
        /// waited for the server before still does. Not one that is emptied, isn't a value yet or has the stored value.
        @Test(.timeLimit(.minutes(1))) func aFieldBeingTypedInIsHeldAsTheAppLeavesTheFront() async throws {
            let (model, session) = try await editableBase()
            let store = try #require(session.ready?.unsentChanges)
            defer { UnsentChanges.removeAll(server: a) }
            let field = TypedField()
            let (window, turn) = try show(field, model: model)
            defer { window.isHidden = true }
            func updates() -> Int { StubURLProtocol.requests.withLock { $0 }.count { $0.contains("rows/update") } }
            func holds(_ typed: [String]) async throws -> Bool {
                for _ in 0..<200 {
                    if try await store.read(HeldInput.self, key: CacheKey.heldInput)?.cells.values.map(\.typed) ?? [] == typed { return true }
                    try await Task.sleep(for: .milliseconds(10))
                }
                return false
            }
            StubURLProtocol.requests.withLock { $0 = [] }
            turn(.active)
            let stored = field.draft.text

            field.draft.text = "Zeile 1"
            turn(.inactive)
            #expect(try await holds(["Zeile 1"]))
            #expect(await session.sendUnsentCells().isEmpty && updates() == 0, "half typed, it stays off the server")
            turn(.active)
            #expect(try await holds([]))
            #expect(field.draft.text == "Zeile 1" && updates() == 0)
            #expect(!UnsentChanges.hasEntries(server: a), "nothing waits: removing the server doesn't warn")

            for text in ["", "-", stored + " "] {
                field.draft.text = text
                turn(.inactive)
                try await Task.sleep(for: .milliseconds(50))
                #expect(try await holds([]), "“\(text)” is held")
                turn(.active)
            }

            field.draft.text = "Zeile 2"
            turn(.inactive)
            #expect(try await holds(["Zeile 2"]))
            StubURLProtocol.offline.withLock { $0 = true }
            turn(.background)
            #expect(await until { model.unsavedDraft(rowId: "r1", propertyId: "p1") == "Zeile 2" }, "the save has failed")
            StubURLProtocol.offline.withLock { $0 = false }
            #expect(try await holds([]))
            turn(.active)

            // Over one that waits.
            field.draft.text = "Zeile 23"
            turn(.inactive)
            #expect(try await holds(["Zeile 23"]))
            #expect(try await keptCells(session).map(\.typed) == ["Zeile 2"])
            turn(.active)
            #expect(try await holds([]))
            #expect(try await keptCells(session).map(\.typed) == ["Zeile 2"])

            // A save that ends late drops what it saved, not what is held since.
            await model.holdInput(rowId: "r1", propertyId: "p1", value: .string("Zeile 3"), typed: "Zeile 3")?.value
            let saved = try #require(model.heldInput(rowId: "r1", propertyId: "p1"))

            // The app ends in the app switcher.
            turn(.inactive)
            #expect(try await holds(["Zeile 23"]))
            #expect(model.dropHeldInput(rowId: "r1", propertyId: "p1", id: saved) == nil)
            try await store.update(HeldInput.self, key: CacheKey.heldInput, initial: HeldInput()) { $0.run = UUID() }
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "Zeile 23"}}}"# }
            #expect(await session.sendUnsentCells().isEmpty && updates() == 1)
            #expect(try await keptCells(session).isEmpty)
            // Nothing typed, kept or held is left: as the window goes, after the session, the field would save or drop it.
            field.draft.text = field.draft.original
            await model.setCell(rowId: "r1", propertyId: "p1", to: nil, typed: "")
            turn(.active)
            #expect(model.heldInput(rowId: "r1", propertyId: "p1") == nil)
            StubURLProtocol.body.withLock { $0 = nil }
            await removeCaches()
        }

        /// A field put back to its stored value, or emptied, after a save that failed or that Docmost refused (a 400 that
        /// names no status): that value goes out, as the server may have got the input, which went out later all the same.
        /// An input that isn't a value leaves the one that waits. A link stored without a scheme gets one, as typed anew:
        /// Docmost refuses it without.
        @Test(.timeLimit(.minutes(1)), arguments: [502, 400], ["", "alt ", "example.com"])
        func aFieldPutBackTakesItsInputBack(status: Int, stored: String) async throws {
            let isLink = stored == "example.com"
            let (model, session) = try await editableBase(type: isLink ? "url" : "text")
            defer { UnsentChanges.removeAll(server: a) }
            let update = "a.example.com/api/bases/rows/update"
            let row = #"{"id": "r1", "cells": \#(stored.isEmpty ? "{}" : #"{"p1": "\#(stored)"}"#)}"#
            StubURLProtocol.body.withLock { $0 = #"{"data": {"items": [\#(row)], "meta": {"hasNextPage": false}}}"# }
            await model.loadRows()
            let field = TypedField()
            let (window, turn) = try show(field, model: model)
            defer { window.isHidden = true }
            turn(.active)

            field.draft.text = "500"
            StubURLProtocol.status.withLock { $0 = status }
            StubURLProtocol.body.withLock { $0 = #"{"message": "Cell validation failed", "errors": []}"# }
            turn(.background)
            #expect(await until(timeout: .seconds(10)) { model.unsavedDraft(rowId: "r1", propertyId: "p1") == "500" }, "the save has failed")
            #expect(try await keptCells(session).map(\.typed) == ["500"])
            turn(.active)

            field.draft.text = "-"
            turn(.background)
            #expect(field.draft.text == "500")
            turn(.active)

            StubURLProtocol.status.withLock { $0 = 200 }
            StubURLProtocol.body.withLock { $0 = #"{"data": \#(row)}"# }
            StubURLProtocol.bodies.withLock { $0 = [:] }
            field.draft.text = stored
            turn(.inactive)
            #expect((model.heldInput(rowId: "r1", propertyId: "p1") != nil) == !stored.isEmpty, "held over the input, as one typed")
            turn(.background)
            #expect(await until(timeout: .seconds(10)) { (try? await keptCells(session).isEmpty) == true }, "the input no longer waits")
            let sent = StubURLProtocol.bodies.withLock { $0[update] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
            let value: JSONValue = stored.isEmpty ? .null : .string(isLink ? "https://example.com" : stored)
            #expect(sent?["cells"]?["p1"] == value, "the stored value, its space at the end too")
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A colleague's value comes in while the cursor is in a field with a kept text, which still waits or has gone to the
        /// server since. What was typed over the text stays and goes out, also the stored value put back: the field jumped to
        /// the kept text or the newer value, and leaving it sent that text or nothing. The text left as it is makes way once
        /// it has gone.
        @Test(.timeLimit(.minutes(1)), arguments: ["old", "", "new", "500"], [false, true])
        func whatIsTypedOverAKeptTextStays(typed: String, isSent: Bool) async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            let update = "a.example.com/api/bases/rows/update"
            func answer(_ text: String) {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "\#(text)"}}}"# }
            }
            answer("old")
            await model.refreshRow("r1")
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("500"), typed: "500")
            StubURLProtocol.status.withLock { $0 = 200 }
            let field = TypedField()
            let (window, turn) = try show(field, model: model)
            defer { window.isHidden = true }
            turn(.active)
            try #require(field.draft.text == "500")

            field.draft.text = typed
            if isSent { _ = await session.sendUnsentCells() }
            answer("theirs")
            await model.refreshRow("r1")
            turn(.active)
            let makesWay = isSent && typed == "500"
            #expect(field.draft.text == (makesWay ? "theirs" : typed))

            StubURLProtocol.bodies.withLock { $0 = [:] }
            answer(typed)
            turn(.background)
            func sent() -> JSONValue? {
                StubURLProtocol.bodies.withLock { $0[update] }.flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }?["cells"]?["p1"]
            }
            if makesWay { try await Task.sleep(for: .milliseconds(200)) } else { _ = await until(timeout: .seconds(5)) { sent() != nil } }
            #expect(sent() == (makesWay ? nil : typed.isEmpty ? .null : .string(typed)))
            #expect(await until(timeout: .seconds(10)) { model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil })
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// `field` on screen, and what turns its app to a scene phase.
        private func show(_ field: TypedField, model: BaseModel) throws -> (window: UIWindow, turn: (ScenePhase) -> Void) {
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = UIHostingController(rootView: TypedFieldView(field: field, model: model))
            window.isHidden = false
            return (window, { phase in
                window.layoutIfNeeded()
                field.phase = phase
                window.layoutIfNeeded()
            })
        }

        /// A field corrected while its first input's request hangs, which then fails: the first input was kept after the
        /// correction had gone out, and overwrote it on the server with the app's next send.
        @Test(.timeLimit(.minutes(1))) func anInputThatFailsLateStaysBehindItsCorrection() async throws {
            let (model, session) = try await editableBase()
            let update = "a.example.com/api/bases/rows/update"
            defer { UnsentChanges.removeAll(server: a) }
            let correction = Mutex<Task<Void, Never>?>(nil)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = update }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                let task = Task { await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu") }
                correction.withLock { $0 = task }
                _ = await until(timeout: .seconds(10)) { model.row(id: "r1")?.cells["p1"] == .string("neu") }
                // The first input fails, everything after it is answered.
                StubURLProtocol.status.withLock { $0 = 500 }
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                    StubURLProtocol.status.withLock { $0 = 200 }
                    StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "neu"}}}"# }
                } }
            } }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("alt"), typed: "alt")
            await correction.withLock { $0 }?.value
            #expect(model.row(id: "r1")?.cells["p1"] == .string("neu"))
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            #expect(try await keptCells(session).isEmpty)

            StubURLProtocol.bodies.withLock { $0 = [:] }
            #expect(await session.sendUnsentCells().isEmpty)
            #expect(StubURLProtocol.bodies.withLock { $0[update] } == nil, "the first input goes nowhere any more")
            await removeCaches()
        }

        /// An input that couldn't be kept (the storage was full for a moment) takes nothing with it once it is saved: the
        /// correction kept meanwhile stays on the device until its own save.
        @Test(.timeLimit(.minutes(1))) func anInputThatWasNotKeptLeavesItsCorrection() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            let directory = try #require(session.ready?.unsentChanges).directory
            let file = directory.appending(path: "\(UnsentStore.name(for: CacheKey.unsentCells)).json", directoryHint: .isDirectory)
            // A folder in the file's place: it can't be written.
            try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
            let correction = Mutex<Task<Void, Never>?>(nil)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "alt"}}}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                try? FileManager.default.removeItem(at: file)
                let task = Task { await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu") }
                correction.withLock { $0 = task }
                _ = await until(timeout: .seconds(10)) { (try? await keptCells(session).map(\.typed)) == ["neu"] }
                // The first one is saved, the correction's save fails.
                StubURLProtocol.beforeNextAnswer.withLock { $0 = { StubURLProtocol.status.withLock { $0 = 500 } } }
            } }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("alt"), typed: "alt")
            await correction.withLock { $0 }?.value
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu")
            #expect(try await keptCells(session).map(\.typed) == ["neu"])
            await removeCaches()
        }

        /// Typed back to an earlier text while that one's save is out: the last input stays on the device until it is saved
        /// itself, though the first one, with the same text, was.
        @Test(.timeLimit(.minutes(1))) func anInputTypedBackIsKeptOnItsOwn() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            let later = Mutex<[Task<Void, Never>]>([]), keptMeanwhile = Mutex<[String]>([])
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "eins"}}}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                let first = try? await keptCells(session).first?.id
                let tasks = ["zwei", "eins"].map { text in
                    Task { await model.setCell(rowId: "r1", propertyId: "p1", to: .string(text), typed: text) }
                }
                later.withLock { $0 = tasks }
                _ = await until(timeout: .seconds(10)) {
                    guard let kept = try? await keptCells(session).first else { return false }
                    return kept.typed == "eins" && kept.id != first
                }
                // The first one is saved; what is kept as the second goes out:
                StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                    let kept = (try? await keptCells(session).map(\.typed)) ?? []
                    keptMeanwhile.withLock { $0 = kept }
                } }
            } }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("eins"), typed: "eins")
            for task in later.withLock({ $0 }) { await task.value }
            #expect(keptMeanwhile.withLock { $0 } == ["eins"])
            #expect(try await keptCells(session).isEmpty)
            await removeCaches()
        }

        /// The app's send (back in the app, the network returning) leaves an input alone while its field's own request is
        /// out: sent twice, the slower one could overwrite a correction. Once that request has failed, it goes.
        @Test(.timeLimit(.minutes(1))) func theAppsSendLeavesAnInputBeingSavedAlone() async throws {
            let (model, session) = try await editableBase()
            let update = "a.example.com/api/bases/rows/update"
            defer { UnsentChanges.removeAll(server: a) }
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = update }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                #expect(await session.sendUnsentCells().isEmpty)
                StubURLProtocol.status.withLock { $0 = 500 }
            } }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            #expect(StubURLProtocol.requests.withLock { $0 }.filter { $0 == update }.count == 1)
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu")
            #expect(try await keptCells(session).map(\.typed) == ["neu"])

            StubURLProtocol.status.withLock { $0 = 200 }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "neu"}}}"# }
            #expect(await session.sendUnsentCells().isEmpty)
            #expect(try await keptCells(session).isEmpty)
            await removeCaches()
        }

        /// A send of kept inputs asked for while one is on its way (back in the app and the network returning at once) goes
        /// after it, with an input kept meanwhile: it used to be dropped, and that input waited for the next return to the
        /// app or network change.
        @Test(.timeLimit(.minutes(1))) func keptInputsSentMeanwhileGoAfterTheRunningSend() async throws {
            let (model, session) = try await editableBase()
            let update = "a.example.com/api/bases/rows/update"
            let (released, release) = AsyncStream<Void>.makeStream()
            defer {
                release.finish()
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = nil }
                StubURLProtocol.status.withLock { $0 = 200 }
                StubURLProtocol.body.withLock { $0 = nil }
                UnsentChanges.removeAll(server: a)
            }
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("eins"), typed: "eins")
            StubURLProtocol.status.withLock { $0 = 200 }

            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {}}}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = update }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { for await _ in released {} } }
            let first = Task { await session.sendUnsentCells() }
            while StubURLProtocol.beforeNextAnswer.withLock({ $0 != nil }) { try await Task.sleep(for: .milliseconds(10)) }
            // Typed while that send waits, after it read the kept inputs; its own save fails too.
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p2", to: .string("zwei"), typed: "zwei")
            StubURLProtocol.status.withLock { $0 = 200 }
            #expect(try await keptCells(session).count == 2)

            var asked = false
            let second = Task {
                asked = true
                return await session.sendUnsentCells()
            }
            while !asked { try await Task.sleep(for: .milliseconds(10)) }
            release.finish()
            #expect(await first.value.isEmpty)
            #expect(await second.value.isEmpty)
            #expect(try await keptCells(session).isEmpty, "the input kept meanwhile went too")
            await removeCaches()
        }

        /// A load while a newer input's save is out doesn't bring back the kept input that one replaces: shown again, it
        /// stayed over the newer value, and went out over it when its field closed.
        @Test func loadDuringASaveKeepsTheReplacedInputAway() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("alt"), typed: "alt")
            StubURLProtocol.status.withLock { $0 = 200 }

            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in await model.load() } }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "neu"}}}"# }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == nil)
            #expect(try await keptCells(session).isEmpty)
            await removeCaches()
        }

        /// A kept input for an entry deleted meanwhile can never go: it is dropped, and named for the notice.
        @Test func keptInputOfAGoneEntryIsDropped() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")

            StubURLProtocol.status.withLock { $0 = 404 }
            StubURLProtocol.body.withLock { $0 = #"{"statusCode": 404, "message": "Row not found"}"# }
            defer {
                StubURLProtocol.status.withLock { $0 = 200 }
                StubURLProtocol.body.withLock { $0 = nil }
            }
            let dropped = await session.sendUnsentCells()
            #expect(dropped.map(\.name) == ["neu"] && dropped.map(\.reason) == ["Row not found"])
            #expect(try await keptCells(session).isEmpty)
            await removeCaches()
        }

        /// Typed in an entry's field as its session ended (401): the text waits for the next sign-in there. It was gone.
        @Test func inputOfAnEndedSessionIsKept() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            let store = try #require(session.ready?.unsentChanges)
            session.handleUnauthorized()
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            let kept = try await store.read([String: UnsentCell].self, key: CacheKey.unsentCells) ?? [:]
            #expect(kept.values.map(\.typed) == ["neu"])
            #expect(model.unsavedDraft(rowId: "r1", propertyId: "p1") == "neu")
            await removeCaches()
        }

        /// A reload whose rows leave out the entry whose sheet is open (past the first page, filtered out) keeps it, as the
        /// server has it now: the sheet said "Entry not found", and what was typed in it went nowhere.
        @Test func reloadKeepsTheOpenEntry() async throws {
            let (model, session) = try await editableBase()
            let info = "a.example.com/api/bases/rows/info", update = "a.example.com/api/bases/rows/update"
            model.openRowId = "r1"
            StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = info }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p2": "ihre"}}}"# }
            } }
            await model.loadRows()
            #expect(model.table.rows.map(\.id) == ["r2"])
            #expect(model.row(id: "r1")?.cells["p2"] == .string("ihre"))

            StubURLProtocol.bodies.withLock { $0[update] = nil }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("neu"), typed: "neu")
            let sent = StubURLProtocol.bodies.withLock { $0[update] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
            #expect(sent?["cells"]?["p1"] == .string("neu"))

            await model.deleteRow("r1")
            StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
            await model.loadRows()
            #expect(model.row(id: "r1") == nil, "deleted, it doesn't come back")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// An entry's sheet shows the entry as the server has it as it opens, back in the app and back online, not as the
        /// list loaded it: a letter typed into the old text sent that back over what others had written since. What is typed
        /// while the answer is on its way stays, and so does a text whose save failed.
        @Test(.timeLimit(.minutes(1))) func anEntrysSheetAsksForItsEntry() async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            let info = "a.example.com/api/bases/rows/info"
            func answer(_ text: String) {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "\#(text)"}}}"# }
            }
            let navigation = ReaderNavigation()
            func sheet(_ phase: ScenePhase) -> some View {
                BaseRowDetailSheet(model: model, route: BaseRowRoute(rowId: "r1"))
                    .environment(session).environment(navigation).environment(\.scenePhase, phase)
            }
            let host = UIHostingController(rootView: sheet(.active))
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            defer { window.isHidden = true }
            func shows(_ text: String) async -> Bool {
                await until(timeout: .seconds(10)) { input(in: host.view, showing: text) != nil }
            }

            answer("as it opens")
            window.rootViewController = host
            window.isHidden = false
            #expect(await shows("as it opens"))

            host.rootView = sheet(.background)
            host.view.layoutIfNeeded()
            answer("back in the app")
            host.rootView = sheet(.active)
            #expect(await shows("back in the app"))

            model.isOffline = true
            host.view.layoutIfNeeded()
            answer("back online")
            model.isOffline = false
            #expect(await shows("back online"))

            host.rootView = sheet(.background)
            host.view.layoutIfNeeded()
            let field = try #require(input(in: host.view, showing: "back online"))
            answer("theirs")
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = info }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                field.becomeFirstResponder()
                try? await Task.sleep(for: .milliseconds(300))
                field.insertText("!")
            } }
            host.rootView = sheet(.active)
            #expect(await until(timeout: .seconds(10)) { model.row(id: "r1")?.cells["p1"] == .string("theirs") })
            try await Task.sleep(for: .milliseconds(200))
            #expect(field.text == "back online!", "typed meanwhile")
            field.deleteBackward()
            field.resignFirstResponder()
            #expect(await shows("theirs"), "typed and taken back")

            field.becomeFirstResponder()
            try await Task.sleep(for: .milliseconds(300))
            field.insertText("!")
            StubURLProtocol.status.withLock { $0 = 500 }
            field.resignFirstResponder()
            #expect(await until(timeout: .seconds(10)) { model.unsavedDraft(rowId: "r1", propertyId: "p1") == "theirs!" })
            StubURLProtocol.status.withLock { $0 = 200 }
            host.rootView = sheet(.background)
            host.view.layoutIfNeeded()
            answer("theirs again")
            host.rootView = sheet(.active)
            #expect(await until(timeout: .seconds(10)) { model.row(id: "r1")?.cells["p1"] == .string("theirs again") })
            #expect(await shows("theirs!"), "its save failed")

            // As the sheet goes, the field sends its text once more: while the session is there.
            answer("theirs!")
            window.rootViewController = nil
            #expect(await until(timeout: .seconds(10)) { (try? await keptCells(session).isEmpty) == true })
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// An answer that comes after a change was saved, or while it is being saved, doesn't undo it, and one that fails says
        /// nothing. A list asked for before the entry, and answered after it, doesn't leave the older one there. An entry the
        /// board leaves out (from a link) doesn't join it, and one set to an option it has no column for yet stays on it.
        @Test func anEntryAskedForKeepsWhatChangedMeanwhile() async throws {
            let (model, session) = try await editableBase()
            let info = "a.example.com/api/bases/rows/info", update = "a.example.com/api/bases/rows/update"
            func answer(_ text: String) {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "\#(text)"}}}"# }
            }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = info }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                answer("saved")
                await model.setCell(rowId: "r1", propertyId: "p1", to: .string("saved"), typed: "saved")
                answer("older")
            } }
            await model.refreshRow("r1")
            #expect(model.row(id: "r1")?.cells["p1"] == .string("saved"))

            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = update }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                answer("older")
                await model.refreshRow("r1")
                #expect(model.row(id: "r1")?.cells["p1"] == .string("being saved"))
                answer("being saved")
            } }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("being saved"), typed: "being saved")
            #expect(model.row(id: "r1")?.cells["p1"] == .string("being saved"))

            model.toast = nil
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.refreshRow("r1")
            StubURLProtocol.status.withLock { $0 = 200 }
            #expect(model.row(id: "r1")?.cells["p1"] == .string("being saved") && model.toast == nil)

            model.openRowId = "r1"
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                answer("newer")
                await model.refreshRow("r1")
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = info }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in answer("newer") } }
            } }
            await model.loadRows()
            #expect(model.row(id: "r1")?.cells["p1"] == .string("newer"))
            let offline = BaseModel(pageId: model.pageId, session: session)
            StubURLProtocol.offline.withLock { $0 = true }
            await offline.load()
            StubURLProtocol.offline.withLock { $0 = false }
            #expect(offline.row(id: "r1")?.cells["p1"] == .string("newer"), "the device's copy is older")

            let (boards, board) = try await boardsOnA()
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r9", "cells": {}}}"# }
            #expect(await board.fetchRowIfNeeded("r9"))
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r9", "cells": {"p1": "theirs"}}}"# }
            await board.refreshRow("r9")
            #expect(board.row(id: "r9")?.cells["p1"] == .string("theirs"))
            #expect(board.columns.map { $0.list.rows.map(\.id) } == [["r1"]])
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "added on the web"}}}"# }
            await board.refreshRow("r1")
            #expect(board.row(id: "r1")?.cells["s"] == .string("added on the web"))
            #expect(board.columns.map { $0.list.rows.map(\.id) } == [["r1"]])
            withExtendedLifetime((session, boards)) {}
            await removeCaches()
        }

        /// A database opened offline shows the device's saved copy and loads by itself once online: its rows stayed as old as
        /// the last visit. One whose rows came from the server doesn't: it would start at its first page again.
        @Test func aSavedCopyLoadsOnceOnline() async throws {
            let (visited, session) = try await editableBase()
            StubURLProtocol.requests.withLock { $0 = [] }
            await visited.networkReturned()
            #expect(StubURLProtocol.requests.withLock { $0 }.isEmpty)

            let model = BaseModel(pageId: visited.pageId, session: session)
            StubURLProtocol.offline.withLock { $0 = true }
            await model.load()
            StubURLProtocol.offline.withLock { $0 = false }
            #expect(model.table.rows.map(\.id) == ["r1"])

            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "b", "properties": [], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}]}}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in StubURLProtocol.body.withLock { $0 = Self.rows("r2") } } }
            await model.networkReturned()
            #expect(model.table.rows.map(\.id) == ["r2"])
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A field with the cursor in it takes a newer value from the server until it is typed in, line breaks and all: the
        /// next letter saved the older text over it. Typed in, its own text stays.
        @Test(.timeLimit(.minutes(1))) func aFocusedFieldTakesTheNewerValue() async throws {
            let (model, session) = try await editableBase()
            func answer(_ text: String) {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"items": [{"id": "r1", "cells": {"p1": "\#(text)"}}], "meta": {"hasNextPage": false}}}"# }
            }
            answer("alt")
            await model.loadRows()
            let property = try #require(model.base?.property(id: "p1"))
            let host = UIHostingController(rootView: Field(model: model, property: property).environment(session))
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            #expect(await until(timeout: .seconds(10)) { input(in: host.view)?.text == "alt" })
            let field = try #require(input(in: host.view))
            field.becomeFirstResponder()
            try await Task.sleep(for: .milliseconds(300))

            StubURLProtocol.bodies.withLock { $0 = [:] }
            answer(#"neu\nvon ihr"#)
            await model.loadRows()
            #expect(await until(timeout: .seconds(5)) { field.text == "neu\nvon ihr" })
            try await Task.sleep(for: .milliseconds(200))
            #expect(field.isFirstResponder, "its line break isn't a Return")

            field.insertText("!")
            answer("noch neuer")
            await model.loadRows()
            try await Task.sleep(for: .milliseconds(200))
            #expect(field.text.contains("!"))
            let update = "a.example.com/api/bases/rows/update"
            #expect(StubURLProtocol.bodies.withLock { $0[update] } == nil, "nothing saved by itself")

            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "ok"}}}"# }
            field.resignFirstResponder()
            #expect(await until(timeout: .seconds(5)) { model.row(id: "r1")?.cells["p1"] == .string("ok") }, "saved once left")
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A kept text that has gone to the server since, while its database stayed open, makes way for the entry as the
        /// server has it, also with the cursor in it or where that is what the list shows. It stayed in its field, and one
        /// more letter sent it back over what others had written. One that goes while the request is out still shows, also
        /// tapped and left unchanged: its field fell back to the old value, and typing there went out over the text.
        @Test(.timeLimit(.minutes(1)), arguments: ["theirs", "old"], [false, true])
        func aKeptTextSentSinceMakesWayForTheServers(text: String, hasCursor: Bool) async throws {
            let (model, session) = try await editableBase()
            defer { UnsentChanges.removeAll(server: a) }
            func answer(_ text: String) {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "\#(text)"}}}"# }
            }
            answer("old")
            await model.refreshRow("r1")
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("mine"), typed: "mine")
            StubURLProtocol.status.withLock { $0 = 200 }
            let property = try #require(model.base?.property(id: "p1"))
            let host = UIHostingController(rootView: Field(model: model, property: property).environment(session))
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            #expect(await until(timeout: .seconds(10)) { input(in: host.view, showing: "mine") != nil })
            let field = try #require(input(in: host.view))
            func setCursor(_ isIn: Bool) async throws {
                if isIn { field.becomeFirstResponder() } else { field.resignFirstResponder() }
                try await Task.sleep(for: .milliseconds(300))
            }
            try await setCursor(hasCursor)

            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/info" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in _ = await session.sendUnsentCells() } }
            await model.refreshRow("r1")
            #expect(try await keptCells(session).isEmpty)
            try await Task.sleep(for: .milliseconds(200))
            #expect(field.text == "mine", "the answer may be older")

            StubURLProtocol.status.withLock { $0 = 500 }
            try await setCursor(true)
            try await setCursor(false)
            #expect(field.text == "mine", "no newer one came")
            StubURLProtocol.status.withLock { $0 = 200 }
            try await setCursor(hasCursor)

            answer(text)
            StubURLProtocol.bodies.withLock { $0 = [:] }
            await model.refreshRow("r1")
            #expect(await until(timeout: .seconds(5)) { field.text == text })
            window.rootViewController = nil
            try await Task.sleep(for: .milliseconds(200))
            #expect(StubURLProtocol.bodies.withLock { $0["a.example.com/api/bases/rows/update"] } == nil, "it doesn't go out again")
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A number a failed save kept shows as it was typed, not the stored one in its format.
        @Test func aKeptNumberShowsInItsField() async throws {
            let (model, session) = try await editableBase(type: "number")
            defer { UnsentChanges.removeAll(server: a) }
            func answer(_ number: Int) { StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": \#(number)}}}"# } }
            answer(5)
            await model.refreshRow("r1")
            let property = try #require(model.base?.property(id: "p1"))
            let host = UIHostingController(rootView: Field(model: model, property: property).environment(session))
            let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            func showsText(_ text: String, in view: UIView) -> Bool {
                view.layoutIfNeeded()
                if let field = view as? UITextField { return field.text == text && field.textColor?.cgColor.alpha == 1 }
                return view.subviews.contains { showsText(text, in: $0) }
            }
            #expect(!showsText("5", in: host.view), "its format shows")
            StubURLProtocol.status.withLock { $0 = 500 }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .number(7), typed: "7")
            StubURLProtocol.status.withLock { $0 = 200 }
            #expect(await until(timeout: .seconds(10)) { showsText("7", in: host.view) })

            // As the field goes, it sends its text once more: while the session is there.
            answer(7)
            window.rootViewController = nil
            #expect(await until(timeout: .seconds(10)) { (try? await keptCells(session).isEmpty) == true })
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        private struct Field: View {
            let model: BaseModel
            let property: BaseProperty

            var body: some View {
                if let row = model.row(id: "r1") {
                    BaseTextFieldEditor(model: model, rowId: row.id, property: property, stored: row.cells[property.id], displayRow: row)
                }
            }
        }

        private func input(in view: UIView, showing text: String? = nil) -> UITextView? {
            view.layoutIfNeeded()
            if let input = view as? UITextView, text == nil || input.text == text { return input }
            return view.subviews.lazy.compactMap { input(in: $0, showing: text) }.first
        }

        /// Whether a file is in its cell: a photo from the camera that isn't goes to Photos.
        @Test func anAttachedFileSaysWhetherItArrived() async throws {
            let (model, session) = try await editableBase()
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.status.withLock { $0 = 500 }
            #expect(await !model.attachFile(rowId: "r1", propertyId: "p1", file: try UploadFile.camera(Data("x".utf8), server: a)))
            StubURLProtocol.status.withLock { $0 = 200 }

            StubURLProtocol.body.withLock { $0 = #"{"id": "f1", "fileName": "Foto.jpg"}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/info" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": [{"id": "f1"}]}}}"# }
            } }
            #expect(await model.attachFile(rowId: "r1", propertyId: "p1", file: try UploadFile.camera(Data("x".utf8), server: a)))

            // On the server, but its cell couldn't be saved.
            StubURLProtocol.body.withLock { $0 = #"{"id": "f2", "fileName": "Foto.jpg"}"# }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { StubURLProtocol.status.withLock { $0 = 500 } } }
            #expect(await !model.attachFile(rowId: "r1", propertyId: "p1", file: try UploadFile.camera(Data("x".utf8), server: a)))
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A kept input the server refuses, as Docmost does a value of the wrong kind (a 400 that names no status), doesn't
        /// hold back the others: which one came first was chance, and those after it stayed on the device.
        @Test func aRefusedKeptInputLetsTheOthersGo() async throws {
            let (model, session) = try await editableBase()
            defer {
                StubURLProtocol.status.withLock { $0 = 200 }
                StubURLProtocol.body.withLock { $0 = nil }
                UnsentChanges.removeAll(server: a)
            }
            StubURLProtocol.status.withLock { $0 = 400 }
            StubURLProtocol.body.withLock { $0 = #"{"message": "Cell validation failed", "errors": []}"# }
            await model.setCell(rowId: "r1", propertyId: "p1", to: .string("eins"), typed: "eins")
            await model.setCell(rowId: "r1", propertyId: "p2", to: .string("zwei"), typed: "zwei")
            #expect(try await keptCells(session).count == 2)

            // Refuses the first one asked for, takes the second.
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                    StubURLProtocol.status.withLock { $0 = 200 }
                    StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {}}}"# }
                } }
            } }
            #expect(await session.sendUnsentCells().isEmpty)
            #expect(try await keptCells(session).count == 1, "the other one went")
            await removeCaches()
        }

        /// A write queued while a's server didn't answer goes nowhere after a switch to b, with a notice: it used to reach b,
        /// taking a's content there. The write before it, which a's server confirms after the switch, leaves b's cache
        /// alone: the late answer stored a's rows there.
        @Test(.timeLimit(.minutes(1))) func writesAroundASwitchStayOnTheirServer() async throws {
            let (model, session) = try await editableBase()
            let other = StoredSession(serverURL: b, token: "b")
            let queued = Mutex<Bool?>(nil)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/update" }
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                // While a's server takes its time, the second change waits in the queue (shown, not yet sent); then the
                // user switches to b.
                queued.withLock { $0 = model.row(id: "r1")?.cells["p2"] == .string("zwei") }
                StubURLProtocol.body.withLock { $0 = nil }  // b's own answers for the switch
                await session.switchTo(other)
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "eins"}}}"# }
            } }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": "eins"}}}"# }
            // Tasks on the main actor start in order, so the second change queues behind the first before the first's
            // request goes out.
            let first = Task { await model.setCell(rowId: "r1", propertyId: "p1", to: .string("eins")) }
            let second = Task { await model.setCell(rowId: "r1", propertyId: "p2", to: .string("zwei")) }
            await first.value
            await second.value
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(queued.withLock { $0 } == true, "the second change waited in the queue")
            #expect(session.ready?.server.url == b)
            #expect(model.toast == String(localized: "Not saved: the app has switched to another server."))
            let key = CacheKey.baseView(model.pageId, viewId: "v1")
            #expect(await DiskCache(scope: b.absoluteString).read(BaseViewSnapshot.self, key: key) == nil, "a's rows in b's cache")
            await removeCaches()
        }

        /// The user switches to b while a's server reads the options for a new choice: nothing goes to b, where a's option
        /// list used to go, and b's cache gets none of a's database.
        @Test(.timeLimit(.minutes(1))) func choiceAddedDuringASwitchStaysOnItsServer() async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            let base = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}]}}"#
            StubURLProtocol.body.withLock { $0 = base }
            await model.load()
            let other = StoredSession(serverURL: b, token: "b")
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/info" }
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = nil }  // b's own answers for the switch
                await session.switchTo(other)
                StubURLProtocol.body.withLock { $0 = base }
            } }
            StubURLProtocol.requests.withLock { $0 = [] }
            let choice = await model.addChoice(named: "Neu", to: "s")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(choice == nil)
            #expect(session.ready?.server.url == b)
            #expect(StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/bases/info"), "the options were read")
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains { $0.hasPrefix("b.example.com/api/bases") })
            #expect(model.toast == String(localized: "Not saved: the app has switched to another server."))
            #expect(await DiskCache(scope: b.absoluteString).read(Base.self, key: CacheKey.base(model.pageId)) == nil)
            await removeCaches()
        }

        /// An entry opened from a link that the table's loaded rows leave out shows its saved changes, and a second change
        /// builds on the first: the sheet kept the old row, and a second tag replaced the first.
        @Test func linkedEntryOutsideTheTableShowsItsChanges() async throws {
            let (model, session) = try await editableBase()
            defer { withExtendedLifetime(session) {} }  // the model holds it unowned
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r9", "cells": {}}}"# }
            #expect(await model.fetchRowIfNeeded("r9"))
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r9", "cells": {"p1": "neu"}}}"# }
            await model.setCell(rowId: "r9", propertyId: "p1", to: .string("neu"))
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.row(id: "r9")?.cells["p1"] == .string("neu"))
            await removeCaches()
        }

        /// The user switches database views while the first view's rows load, and the second view's rows arrive first.
        @Test func lateRowsAnswerKeepsTheNewView() async throws {
            let session = try await sessionOnA()
            let pageId = "base-\(UUID().uuidString)"
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(pageId)") }
            let model = BaseModel(pageId: pageId, session: session)
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "properties": [], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}, {"id": "v2", "name": "B", "type": "table", "position": "b"}]}}"#
            }
            await model.load()
            let second = try #require(model.views.last)
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.select(second)
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.table.rows.map(\.id) == ["r2"] && !model.isLoadingRows)
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(pageId, viewId: "v2"))
            #expect(snapshot?.table?.rows.map(\.id) == ["r2"], "the second view's offline copy")
            await removeCaches()
        }

        /// Rows that fail to load show the error with "Try Again" instead of "No entries"; saved rows stay with a short
        /// notice (on opening, the page gives it), and a load cancelled by leaving the screen shows none.
        @Test func failedRowsLoadShowsTheError() async throws {
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // The rows request gets the base as its answer too, which isn't a page of rows.
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "b", "properties": [], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}]}}"# }
            await model.load()
            #expect(model.rowsError != nil && model.toast == nil)
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            await model.loadRows()
            StubURLProtocol.offline.withLock { $0 = true }
            await model.load()
            let reopened = BaseModel(pageId: model.pageId, session: session)
            await reopened.load()
            StubURLProtocol.offline.withLock { $0 = false }
            #expect(model.table.rows.map(\.id) == ["r1"] && model.rowsError == nil && model.toast != nil)
            #expect(reopened.table.rows.map(\.id) == ["r1"] && reopened.toast == nil, "the page reports it itself")
            model.toast = nil
            let leaving = Task { await model.load() }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { leaving.cancel() } }
            await leaving.value
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.toast == nil)
            await removeCaches()
        }

        /// Reopened during a server error, the saved database shows with a notice (only offline, the page gives it); once
        /// deleted for good or no longer shared (404, 403), it shows the error and drops its saved copy and rows.
        @Test func goneDatabaseDropsItsSavedCopy() async throws {
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "b", "properties": [], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}]}}"# }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            await model.loadRows()
            StubURLProtocol.status.withLock { $0 = 500 }
            let failing = BaseModel(pageId: model.pageId, session: session)
            await failing.load()
            StubURLProtocol.status.withLock { $0 = 404 }
            StubURLProtocol.body.withLock { $0 = #"{"statusCode": 404, "message": "Page not found"}"# }
            let gone = BaseModel(pageId: model.pageId, session: session)
            await gone.load()
            StubURLProtocol.status.withLock { $0 = 200 }
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(failing.table.rows.map(\.id) == ["r1"] && failing.toast != nil)
            let shown: APIError? = if case .failed(let error) = gone.state { error as? APIError } else { nil }
            #expect(shown == .notFound(message: "Page not found"))
            let cache = try #require(session.ready?.cache)
            #expect(await cache.read(Base.self, key: CacheKey.base(model.pageId)) == nil)
            #expect(await cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1")) == nil)
            await removeCaches()
        }

        /// The user switches views while "Load More" waits, and the request fails: the view now shown gets no error toast.
        @Test func failedLoadMoreShowsNoToastInTheNewView() async throws {
            let session = try await sessionOnA()
            let pageId = "base-\(UUID().uuidString)"
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(pageId)") }
            let model = BaseModel(pageId: pageId, session: session)
            // A table and a board by "s" (only the "No value" column); the rows request gets the base as its answer too.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}, {"id": "v2", "name": "B", "type": "kanban", "position": "b", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            let table = try #require(model.views.first), board = try #require(model.views.last)
            let more = #"{"data": {"items": [{"id": "r1", "cells": {}}], "meta": {"hasNextPage": true, "nextCursor": "c"}}}"#
            StubURLProtocol.body.withLock { $0 = more }
            await model.loadRows()
            /// While the next request waits, switches to `view`, whose rows have more; that request then gets the stub's
            /// user, not a page of rows.
            func switchWhileLoadingMore(to view: BaseView) {
                StubURLProtocol.body.withLock { $0 = more }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                    await model.select(view)
                    StubURLProtocol.body.withLock { $0 = nil }
                } }
            }
            switchWhileLoadingMore(to: board)
            await model.loadMoreTable()
            #expect(model.selectedView == board && model.toast == nil, "the table's request")
            switchWhileLoadingMore(to: table)
            await model.loadMore(columnId: BaseKanbanColumn.noValueId)
            #expect(model.selectedView == table && model.toast == nil, "the board's request")
            await removeCaches()
        }

        /// The user switches to another table (or board) while the first one's "Load More" waits, and reaches its end:
        /// its own page goes out at once. One key held the list of every view, so its spinner ran with nothing asked.
        @Test(arguments: ["table", "kanban"]) func loadMoreOfAnotherViewGoesOut(type: String) async throws {
            let (model, session) = try await twoViewsWithMore(type)
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            let second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2", next: "c") }
                await model.select(second)
                StubURLProtocol.body.withLock { $0 = Self.rows("r3", next: nil) }
                await Self.loadMore(model)
                // The first view's page.
                StubURLProtocol.body.withLock { $0 = Self.rows("late", next: nil) }
            } }
            await Self.loadMore(model)
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.selectedView == second)
            #expect(Self.shownRows(model) == ["r2", "r3"])
            #expect(Self.shownList(model)?.hasMore == false)
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// The table or a board's column loads anew while its "Load More" waits (a pull to refresh, a stale cursor that
        /// starts the view again): the new first page's next goes out at once, and the older answer stays out of the new
        /// list. The waiting request held the list, so nothing was asked, and its answer joined the new rows.
        @Test(arguments: ["table", "kanban"]) func listLoadedAnewGoesOnFromItsFirstPage(type: String) async throws {
            let (model, session) = try await twoViewsWithMore(type)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2", next: "c2") }
                await model.loadRows()
                StubURLProtocol.body.withLock { $0 = Self.rows("r3", next: nil) }
                await Self.loadMore(model)
                // The page after "c".
                StubURLProtocol.body.withLock { $0 = Self.rows("late", next: "c3") }
            } }
            await Self.loadMore(model)
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(Self.shownRows(model) == ["r2", "r3"])
            #expect(Self.shownList(model)?.hasMore == false)
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// One look at the end of a table or column loads one page, also where the filter leaves one hit a page: it asked
        /// for each new cursor, and every page came.
        @Test(.timeLimit(.minutes(1)), arguments: ["table", "kanban"], [50, 1])
        func theEndLoadsOnePageALook(type: String, pageSize: Int) async throws {
            let (model, session) = try await twoViewsWithMore(type)
            let base = try #require(model.base), view = try #require(model.selectedView)
            let list = Group {
                if type == "kanban" {
                    BaseKanbanView(model: model, base: base, view: view) { _ in }
                } else {
                    BaseTableView(model: model, base: base, view: view) { EmptyView() } onOpen: { _ in }
                }
            }
            try await expectOnePageALook(list.environment(session), path: "a.example.com/api/bases/rows", pageSize: pageSize,
                                         total: pageSize == 1 ? 40 : 200) { Self.shownRows(model).count } load: { await model.loadRows() }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A page that fails leaves "Try Again" at the end of the table or column: only the last row's showing asked for
        /// it, so after a failure the spinner ran on with nothing asked. The next try, or the list loading anew, takes
        /// it away.
        @Test(arguments: ["table", "kanban"]) func failedPageOffersTryAgain(type: String) async throws {
            let (model, session) = try await twoViewsWithMore(type)
            let column = type == "kanban" ? BaseKanbanColumn.noValueId : nil
            func failPage() async {
                StubURLProtocol.offline.withLock { $0 = true }
                await Self.loadMore(model)
                StubURLProtocol.offline.withLock { $0 = false }
            }
            await failPage()
            #expect(model.loadMoreFailed(columnId: column) && model.toast != nil)
            #expect(Self.shownRows(model) == ["r1"] && Self.shownList(model)?.hasMore == true)
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: "c") }
            await model.loadRows()
            #expect(!model.loadMoreFailed(columnId: column), "loaded anew")
            await failPage()
            StubURLProtocol.body.withLock { $0 = Self.rows("r2", next: nil) }
            await Self.loadMore(model)
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(!model.loadMoreFailed(columnId: column), "tried again")
            #expect(Self.shownRows(model) == ["r1", "r2"])
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A card set to a status the board hides leaves the board, but its detail sheet keeps showing it and saving edits.
        @Test func cardInHiddenColumnStaysInItsSheet() async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // Board by "s" that hides "done"; the rows request gets the base as its answer too, so rows load again below.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select", "typeOptions": {"choices": [{"id": "done", "name": "Done"}]}}], "views": [{"id": "v1", "name": "Board", "type": "kanban", "config": {"groupByPropertyId": "s", "hiddenChoiceIds": ["done"]}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "done"}}}"# }
            await model.setCell(rowId: "r1", propertyId: "s", to: .string("done"))
            #expect(model.columns.map(\.list.rows.count) == [0], "the card left the board")
            #expect(model.row(id: "r1")?.cells["s"] == .string("done"), "the detail sheet still shows it")
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {}}}"# }
            await model.setCell(rowId: "r1", propertyId: "s", to: nil)
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r1"]], "a further edit saves and brings it back")
            await removeCaches()
        }

        /// The board reloads while the user sets a card to a hidden status, and the reload answers without the card.
        @Test func lateRowsAnswerKeepsTheCardInItsSheet() async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // Board by "s" that hides "done"; the rows request gets the base as its answer too, so rows load again below.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select", "typeOptions": {"choices": [{"id": "done", "name": "Done"}]}}], "views": [{"id": "v1", "name": "Board", "type": "kanban", "config": {"groupByPropertyId": "s", "hiddenChoiceIds": ["done"]}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            await model.loadRows()
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "done"}}}"# }
                await model.setCell(rowId: "r1", propertyId: "s", to: .string("done"))
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r2"]], "the reload's answer shows")
            #expect(model.row(id: "r1")?.cells["s"] == .string("done"), "the detail sheet still shows the card")
            await removeCaches()
        }

        /// An option added from a card to the board's grouping property gets its column at once, and the card the
        /// picker sets to it moves there; the other columns keep what they loaded. Only a load built the columns, so
        /// the card left the board, and its offline copy, until a refresh.
        @Test func newGroupingOptionGetsItsColumn() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: "c") }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = Self.boardBase }
            Self.answerOptionsUpdate()
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            let choice = try #require(await model.addChoice(named: "Blocked", to: "s"))
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "\#(choice.id)"}, "position": "r1"}}"# }
            await model.setCell(rowId: "r1", propertyId: "s", to: .string(choice.id))
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map(\.id) == [choice.id, BaseKanbanColumn.noValueId], "before \"No value\", as on the web")
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r1"], []], "the card is in the new column")
            #expect(model.columns.last?.list.cursor == "c", "\"No value\" keeps its next page")
            let copy = await DiskCache(scope: a.absoluteString).read(
                BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1")
            )
            #expect(copy?.columns?.map { $0.list.rows.map(\.id) } == [["r1"], []], "the offline copy has it there too")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// The same while the board loads: the load's answer, from before the option, keeps its column and the card
        /// in it.
        @Test func optionAddedWhileTheBoardLoadsKeepsItsColumn() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows" }
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.boardBase }
                Self.answerOptionsUpdate()
                guard let choice = await model.addChoice(named: "Blocked", to: "s") else { return }
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "\#(choice.id)"}}}"# }
                await model.setCell(rowId: "r1", propertyId: "s", to: .string(choice.id))
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map(\.name) == ["Blocked", nil])
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r1"], []], "the card stays in the new column")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// The user edits a card and switches to a board without it before the answer arrives.
        @Test func lateWriteAnswerKeepsTheNewView() async throws {
            let (session, model) = try await boardsOnA()
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            let second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.select(second)
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"t": "x"}}}"# }
            } }
            await model.setCell(rowId: "r1", propertyId: "t", to: .string("x"))
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r2"]])
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v2"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [["r2"]], "the second view's offline copy")
            await removeCaches()
        }

        /// The user edits a card and switches to a board that shows it too before the answer arrives.
        @Test func lateWriteAnswerUpdatesTheNewView() async throws {
            let (session, model) = try await boardsOnA()
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            let second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
                await model.select(second)
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"t": "x"}}}"# }
            } }
            await model.setCell(rowId: "r1", propertyId: "t", to: .string("x"))
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.row(id: "r1")?.cells["t"] == .string("x"))
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v2"))
            #expect(snapshot?.columns?.first?.list.rows.first?.cells["t"] == .string("x"), "the second view's offline copy")
            await removeCaches()
        }

        /// The user creates an entry while the view's rows load, and the server read them before the entry was made: the
        /// rows' answer doesn't take it away again. It did, and its open sheet said it no longer existed and dropped what
        /// was typed into it.
        @Test(arguments: [false, true]) func rowCreatedDuringALoadStays(board: Bool) async throws {
            let (model, session): (BaseModel, AppSession)
            if board {
                (session, model) = try await boardsOnA()
            } else {
                (model, session) = try await editableBase()
            }
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r3", "cells": {}, "position": "z"}}"# }
                let created = await model.createRow()
                #expect(created?.id == "r3")
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            let shown = board ? model.columns.flatMap { $0.list.rows.map(\.id) } : model.table.rows.map(\.id)
            #expect(shown == ["r1", "r3"])
            #expect(model.row(id: "r3") != nil, "its sheet finds it")
            _ = session
            await removeCaches()
        }

        /// A load's answer that arrives after a newer load's doesn't replace it: a row deleted on the server meanwhile
        /// came back, and opening it failed.
        @Test(arguments: [false, true]) func olderLoadAnswerYieldsToTheNewer(board: Bool) async throws {
            let (model, session): (BaseModel, AppSession)
            if board {
                (session, model) = try await boardsOnA()
            } else {
                (model, session) = try await editableBase()
            }
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
                await model.loadRows()
                StubURLProtocol.body.withLock { $0 = #"{"data": {"items": [{"id": "r1", "cells": {}, "position": "a"}, {"id": "r2", "cells": {}, "position": "b"}], "meta": {"hasNextPage": false}}}"# }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            let shown = board ? model.columns.flatMap { $0.list.rows.map(\.id) } : model.table.rows.map(\.id)
            #expect(shown == ["r1"])
            #expect(!model.isLoadingRows)
            _ = session
            await removeCaches()
        }

        /// The user creates an entry and switches to another board before the answer arrives.
        @Test func lateCreateAnswerKeepsTheNewView() async throws {
            let (session, model) = try await boardsOnA()
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            let second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.select(second)
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r3", "cells": {}}}"# }
            } }
            let created = await model.createRow()
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r2"]])
            #expect(created == nil && model.lastCreatedRowId == nil, "no detail sheet opens there")
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v2"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [["r2"]], "the second view's offline copy")
            await removeCaches()
        }

        /// The user deletes a card and switches to a board without it before the delete fails.
        @Test func failedDeleteKeepsTheNewView() async throws {
            let (session, model) = try await boardsOnA()
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            let second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.select(second)
                // An empty answer isn't JSON, so the delete fails.
                StubURLProtocol.body.withLock { $0 = "" }
            } }
            await model.deleteRow("r1")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r2"]] && model.toast != nil)
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v2"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [["r2"]], "the second view's offline copy")
            await removeCaches()
        }

        /// A reload the server answered before a delete arrives after it: the deleted card stays gone; it used to come back
        /// until the next reload.
        @Test func reloadAnsweredBeforeTheDeleteKeepsTheCardGone() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = #"{"data": {}}"# }
                await model.deleteRow("r1")
                StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            } }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.row(id: "r1") == nil)
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [[]], "the offline copy")
            await removeCaches()
        }

        /// Table A, then B, then A again (offline, so its saved copy shows) while a delete runs that then fails: the entry
        /// shows once; the saved copy used to bring it back besides the restored one.
        @Test func failedDeleteAfterSwitchingBackShowsTheEntryOnce() async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            defer { UserDefaults.standard.removeObject(forKey: "base.view.\(model.pageId)") }
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}, {"id": "v2", "name": "B", "type": "table", "position": "b"}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
            await model.loadRows()
            let first = try #require(model.views.first), second = try #require(model.views.last)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.select(second)
                StubURLProtocol.offline.withLock { $0 = true }
                await model.select(first)
                StubURLProtocol.offline.withLock { $0 = false }
                // An empty answer isn't JSON, so the delete fails.
                StubURLProtocol.body.withLock { $0 = "" }
            } }
            await model.deleteRow("r1")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.table.rows.map(\.id) == ["r1"])
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1"))
            #expect(snapshot?.table?.rows.map(\.id) == ["r1"], "the offline copy")
            await removeCaches()
        }

        /// The user edits a card and deletes it before the edit's answer arrives. A delete that fails brings the card back.
        @Test func lateWriteAnswerKeepsTheCardDeleted() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.offline.withLock { $0 = true }
            await model.deleteRow("r1")
            StubURLProtocol.offline.withLock { $0 = false }
            try #require(model.columns.map { $0.list.rows.map(\.id) } == [["r1"]], "the failed delete")
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"t": "x"}}}"# }
            // Tasks on the main actor start in order, so the delete queues behind the edit before its request goes out.
            let editing = Task { await model.setCell(rowId: "r1", propertyId: "t", to: .string("x")) }
            await Task { await model.deleteRow("r1") }.value
            await editing.value
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [[]] && model.row(id: "r1") == nil)
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [[]], "the offline copy")
            await removeCaches()
        }

        /// The user edits a card and deletes it before the edit's answer arrives; the edit saves, but the delete fails.
        @Test func failedDeleteKeepsTheCardInTheOfflineCopy() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"t": "x"}}}"# }
            // The edit's answer still arrives; the delete queued behind it then finds no connection.
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { StubURLProtocol.offline.withLock { $0 = true } } }
            let editing = Task { await model.setCell(rowId: "r1", propertyId: "t", to: .string("x")) }
            await Task { await model.deleteRow("r1") }.value
            await editing.value
            StubURLProtocol.offline.withLock { $0 = false }
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r1"]])
            let snapshot = await session.ready?.cache.read(BaseViewSnapshot.self, key: CacheKey.baseView(model.pageId, viewId: "v1"))
            #expect(snapshot?.columns?.map { $0.list.rows.map(\.id) } == [["r1"]], "the offline copy")
            await removeCaches()
        }

        /// Leaving a database with no saved copy while it loads shows no error on return (code review R43): the cancelled
        /// load counted as failed, and "Something went wrong" showed until the next load ended.
        @Test func cancelledDatabaseLoadIsNoFailure() async throws {
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.unanswered.withLock { $0 = 1 }
            let loading = Task { await model.load() }
            #expect(await until { StubURLProtocol.requests.withLock { $0.contains { $0.hasSuffix("/api/bases/info") } } })
            loading.cancel()
            await loading.value
            StubURLProtocol.unanswered.withLock { $0 = 0 }
            if case .failed = model.state { Issue.record("The cancelled load shows as failed") }
            await removeCaches()
        }

        /// Leaving a board while its columns load cancels their requests (code review R45): as tasks of their own they ran
        /// on, and the board's load waited for them.
        @Test func leavingABoardCancelsItsColumns() async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // A board by "s" (only the "No value" column); the rows request gets the base as its answer too.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "kanban", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = nil }
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.unanswered.withLock { $0 = 1 }
            let loading = Task { await model.loadRows() }
            #expect(await until { !StubURLProtocol.requests.withLock { $0.isEmpty } })
            loading.cancel()
            let ended = Mutex(false)
            Task { await loading.value; ended.withLock { $0 = true } }
            // Well before the request's own timeout (30 s), which would end the load even if nothing cancelled it.
            #expect(await until(timeout: .seconds(10)) { ended.withLock { $0 } }, "The column's request ran on after leaving")
            StubURLProtocol.unanswered.withLock { $0 = 0 }
            await removeCaches()
        }

        /// The user deletes an entry, and a reload and "Load More" answer with it before the server has applied the delete.
        @Test(arguments: ["table", "kanban"]) func lateRowsAnswerKeepsTheEntryDeleted(type: String) async throws {
            let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
            await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // A table or a board by "s" (only the "No value" column); the rows request gets the base as its answer too.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "\#(type)", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = #"{"data": {"items": [{"id": "r1", "cells": {}}], "meta": {"hasNextPage": true, "nextCursor": "c"}}}"# }
            await model.loadRows()
            try #require(model.row(id: "r1") != nil)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                await model.loadRows()
                await model.loadMoreTable()
                await model.loadMore(columnId: BaseKanbanColumn.noValueId)
            } }
            await model.deleteRow("r1")
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.row(id: "r1") == nil)
            await removeCaches()
        }

        /// A card dropped on another one lands above it, or below it with `below`, and the board shows the new order
        /// while the move is saved.
        @Test func movedCardLandsBesideItsAnchor() async throws {
            let (session, model) = try await boardsOnA()
            let column = try #require(model.columns.first).id
            func order(afterMoving rowId: String, beside anchorId: String, below: Bool) async -> [String] {
                StubURLProtocol.body.withLock {
                    $0 = #"{"data": {"items": [{"id": "r1", "cells": {}, "position": "a0"}, {"id": "r2", "cells": {}, "position": "a1"}, {"id": "r3", "cells": {}, "position": "a2"}], "meta": {"hasNextPage": false}}}"#
                }
                await model.loadRows()
                let shown = Mutex<[String]>([])
                StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                    shown.withLock { $0 = model.columns.first?.list.rows.map(\.id) ?? [] }
                } }
                await model.moveCard(rowId, to: column, beside: anchorId, below: below)
                return shown.withLock { $0 }
            }

            #expect(await order(afterMoving: "r3", beside: "r1", below: false) == ["r3", "r1", "r2"])
            #expect(await order(afterMoving: "r1", beside: "r3", below: true) == ["r2", "r3", "r1"])
            #expect(await order(afterMoving: "r3", beside: "r2", below: false) == ["r1", "r3", "r2"])
            StubURLProtocol.body.withLock { $0 = nil }
            // The model holds its session unowned.
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// Cards whose keys can't be read leave no place to sort into: the board says so (code review R29). The card went
        /// nowhere without a word.
        @Test func cardWithoutAPlaceSaysSo() async throws {
            let (session, model) = try await boardsOnA()
            let column = try #require(model.columns.first).id
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"items": [{"id": "r1", "cells": {}, "position": "?"}, {"id": "r2", "cells": {}, "position": "!"}, {"id": "r3", "cells": {}, "position": "~"}], "meta": {"hasNextPage": false}}}"#
            }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            await model.moveCard("r3", to: column, beside: "r2", below: false)
            #expect(model.toast == String(localized: "This can't be placed there."))
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        // MARK: Helpers

        /// A file goes into the cell as the server has it: a collaborator's file added since the rows loaded stays. Also
        /// into a row the view no longer holds (another view meanwhile), where the upload went nowhere without a word.
        @Test(arguments: [true, false]) func aFileJoinsTheServersFiles(isShown: Bool) async throws {
            let (model, session) = try await editableBase()
            if !isShown {
                StubURLProtocol.body.withLock { $0 = Self.rows("r2") }
                await model.loadRows()
            }
            let update = "a.example.com/api/bases/rows/update"
            StubURLProtocol.bodies.withLock { $0[update] = nil }
            StubURLProtocol.body.withLock { $0 = #"{"id": "f2", "fileName": "neu.pdf"}"# }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/bases/rows/info" }
            defer { StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil } }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": [{"id": "f1", "fileName": "ihre.pdf"}]}}}"# }
            } }
            let file = try UploadFile.camera(Data("x".utf8), server: a)
            await model.attachFile(rowId: "r1", propertyId: "p1", file: file)
            #expect(Self.sentFiles(update) == ["f1", "f2"])
            StubURLProtocol.beforeNextAnswer.withLock { $0 = nil }

            // Taken out again, only that file goes; the list it was tapped in may be older.
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": [{"id": "f1"}, {"id": "f2"}, {"id": "f3"}]}}}"# }
            await model.removeFile("f2", rowId: "r1", propertyId: "p1")
            #expect(Self.sentFiles(update) == ["f1", "f3"])
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// An option or a person ticked or unticked in a cell that holds several changes that one alone, in the cell as the
        /// server has it: the app sent the list it had loaded, and what a collaborator ticked since was gone.
        @Test func aTickJoinsTheServersTicks() async throws {
            let (model, session) = try await editableBase()
            let update = "a.example.com/api/bases/rows/update"
            func ticks(after server: String, _ id: String, _ isListed: Bool) async -> [JSONValue]? {
                StubURLProtocol.bodies.withLock { $0[update] = nil }
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": \#(server)}}}"# }
                await model.setListed(id, isListed, rowId: "r1", propertyId: "p1")
                let sent = StubURLProtocol.bodies.withLock { $0[update] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
                return sent?["cells"]?["p1"]?.arrayValue
            }
            #expect(await ticks(after: #"["a", "b"]"#, "c", true) == ["a", "b", "c"], "b came from someone else")
            #expect(await ticks(after: #"["a", "b", "c"]"#, "a", false) == ["b", "c"])
            #expect(await ticks(after: #"["a", "c"]"#, "c", true) == ["a", "c"], "someone else ticked it too")
            #expect(await ticks(after: #""a""#, "b", true) == ["a", "b"], "one person, from before the property took several")
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A date is changed in the cell as the server has it: the app wrote back the end it had loaded, and the one a
        /// collaborator had set since was gone.
        @Test func aDateChangesOnTheServersDate() async throws {
            let (model, session) = try await editableBase()
            let update = "a.example.com/api/bases/rows/update"
            func sent(server: String, _ change: @escaping @MainActor @Sendable (BaseDateCell?) -> JSONValue?) async -> JSONValue? {
                StubURLProtocol.bodies.withLock { $0[update] = nil }
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"p1": \#(server)}}}"# }
                await model.changeDate(rowId: "r1", propertyId: "p1", change)
                let body = StubURLProtocol.bodies.withLock { $0[update] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
                return body?["cells"]?["p1"]
            }
            let day: JSONValue = ["start": "2026-12-28"]
            func moved(to start: String) throws -> @MainActor @Sendable (BaseDateCell?) -> JSONValue? {
                let start = try #require(BaseDateCell(["start": .string(start)])).start
                return { BaseDateCell(start: start, end: $0?.end).value(asObject: true) }
            }
            // Shown empty; someone else added the date meanwhile.
            #expect(await sent(server: #"{"start": "2026-12-28"}"#) { current in
                if current != nil { return nil }
                return ["start": "2026-12-29"]
            } == day)
            #expect(await sent(server: #"{"start": "2026-12-28"}"#, try moved(to: "2026-12-28")) == nil, "nothing changes")
            // Shown is the day alone; the end came since.
            #expect(await sent(server: #"{"start": "2026-12-28", "end": "2026-12-31"}"#, try moved(to: "2026-12-27"))
                    == ["start": "2026-12-27", "end": "2026-12-31"])
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// The ids of the files in "p1" that the last row update sent; nil if none went out.
        private static func sentFiles(_ path: String) -> [String]? {
            let sent = StubURLProtocol.bodies.withLock { $0[path] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
            return sent?["cells"]?["p1"]?.arrayValue?.compactMap { $0["id"]?.stringValue }
        }

        /// The edit and the delete after it both fail: the entry comes back as the server has it, not with the edit.
        @Test func failedDeleteLeavesOutAFailedEdit() async throws {
            let (session, model) = try await boardsOnA()
            StubURLProtocol.offline.withLock { $0 = true }
            let editing = Task { await model.setCell(rowId: "r1", propertyId: "t", to: .string("x")) }
            await Task { await model.deleteRow("r1") }.value
            await editing.value
            StubURLProtocol.offline.withLock { $0 = false }
            let row = model.row(id: "r1")
            #expect(row != nil && row?.cells["t"] == nil, "the failed delete brings it back")
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A card shows in one column: one a collaborator moved between two columns' answers, or before a column's next
        /// page came, showed in both, and "Next Entry" went back and forth between its two places.
        @Test func aCardShowsInOneColumn() async throws {
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select", "typeOptions": {"choices": [{"id": "done", "name": "Done"}]}}], "views": [{"id": "v1", "name": "Board", "type": "kanban", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            // Every column gets the same answer.
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: "c") }
            await model.loadRows()
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [["r1"], []])
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: nil) }
            await model.loadMore(columnId: BaseKanbanColumn.noValueId)
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(model.columns.map { $0.list.rows.map(\.id) } == [[], ["r1"]], "where the newer answer has it")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A card moved while a column's next page loads stays where the user put it: the page, read before the move, has it
        /// in the column someone else had moved it to, and took it there.
        @Test func aColumnsLatePageKeepsAMovedCard() async throws {
            let (model, session) = try await editableBase()
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select", "typeOptions": {"choices": [{"id": "open", "name": "Open"}, {"id": "done", "name": "Done"}]}}], "views": [{"id": "v2", "name": "Board", "type": "kanban", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: "c") }
            await model.loadRows()
            func cards() -> [[String]] { model.columns.map { $0.list.rows.map(\.id) } }
            #expect(cards() == [["r1"], [], []])
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { @MainActor in
                StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "done"}, "position": "a0"}}"# }
                await model.moveCard("r1", to: "done")
                #expect(cards() == [[], ["r1"], []])
                StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: nil) }
            } }
            await model.loadMore(columnId: BaseKanbanColumn.noValueId)
            StubURLProtocol.beforeNextAnswer.withLock { $0 = nil }
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(cards() == [[], ["r1"], []])
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A card set to an option others added since the board loaded shows in its old column. Reordered there it sends its
        /// place alone: the old option went out with it, over theirs. A move or a delete that fails leaves it there: it
        /// showed in the column it was meant for, where another try sent nothing, or not at all.
        @Test func aCardWithANewOptionKeepsItAndItsColumn() async throws {
            let (model, session) = try await editableBase()
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select", "typeOptions": {"choices": [{"id": "done", "name": "Done"}]}}], "views": [{"id": "v2", "name": "Board", "type": "kanban", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"items": [{"id": "r1", "cells": {"s": "done"}, "position": "a0"}, {"id": "r2", "cells": {"s": "done"}, "position": "a1"}], "meta": {"hasNextPage": false}}}"#
            }
            await model.loadRows()
            func cards() -> [[String]] { model.columns.map { $0.list.rows.map(\.id) } }
            func move(to column: String, beside anchor: String? = nil, answer: String) async -> JSONValue? {
                StubURLProtocol.bodies.withLock { $0 = [:] }
                StubURLProtocol.body.withLock { $0 = answer }
                await model.moveCard("r1", to: column, beside: anchor, below: true)
                return StubURLProtocol.bodies.withLock { $0["a.example.com/api/bases/rows/update"] }
                    .flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
            }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "r1", "cells": {"s": "new"}, "position": "a0"}}"# }
            await model.refreshRow("r1")
            #expect(cards() == [["r1", "r2"], []])

            let reordered = await move(to: "done", beside: "r2", answer: #"{"data": {"id": "r1", "cells": {"s": "new"}, "position": "a2"}}"#)
            #expect(reordered?["position"]?.stringValue != nil && reordered?["cells"]?["s"] == nil)
            #expect(cards() == [["r2", "r1"], []])

            StubURLProtocol.status.withLock { $0 = 500 }
            _ = await move(to: BaseKanbanColumn.noValueId, answer: "")
            #expect(cards() == [["r2", "r1"], []], "the move failed")
            await model.deleteRow("r1")
            #expect(cards() == [["r2", "r1"], []], "the delete failed")
            StubURLProtocol.status.withLock { $0 = 200 }
            let moved = await move(to: BaseKanbanColumn.noValueId, answer: #"{"data": {"id": "r1", "cells": {}, "position": "a3"}}"#)
            #expect(moved?["cells"]?["s"] == .null)
            #expect(cards() == [["r2"], ["r1"]])
            StubURLProtocol.body.withLock { $0 = nil }
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// The database of `boardsOnA`, as `bases/info` answers.
        private static let boardBase = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "kanban", "position": "a", "config": {"groupByPropertyId": "s"}}, {"id": "v2", "name": "B", "type": "kanban", "position": "b", "config": {"groupByPropertyId": "s"}}]}}"#

        /// The next options update gets the server's answer: the select "s" with the options it was sent.
        nonisolated private static func answerOptionsUpdate() {
            let path = "a.example.com/api/bases/properties/update"
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = path }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = {
                let sent = StubURLProtocol.bodies.withLock { $0[path] }.flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }
                let answer: JSONValue = ["data": ["property": ["id": "s", "name": "S", "type": "select", "typeOptions": sent?["typeOptions"] ?? .null]]]
                StubURLProtocol.body.withLock { $0 = (try? JSONEncoder().encode(answer)).map { String(decoding: $0, as: UTF8.self) } }
            } }
        }

        /// Signed in to a: a database with two views of `type` (boards by "s", so only the "No value" column), the first
        /// showing r1 with a next page behind the cursor "c".
        private func twoViewsWithMore(_ type: String) async throws -> (BaseModel, AppSession) {
            let session = try await sessionOnA()
            let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
            // The rows request gets the base as its answer too, so the rows load again below.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"id": "b", "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "\#(type)", "position": "a", "config": {"groupByPropertyId": "s"}}, {"id": "v2", "name": "B", "type": "\#(type)", "position": "b", "config": {"groupByPropertyId": "s"}}]}}"#
            }
            await model.load()
            StubURLProtocol.body.withLock { $0 = Self.rows("r1", next: "c") }
            await model.loadRows()
            StubURLProtocol.body.withLock { $0 = nil }
            try #require(Self.shownRows(model) == ["r1"] && Self.shownList(model)?.cursor == "c")
            return (model, session)
        }

        /// The table's rows, or those of the board's column.
        private static func shownList(_ model: BaseModel) -> BaseRowList? {
            model.selectedView?.kind == .kanban ? model.columns.first?.list : model.table
        }

        private static func shownRows(_ model: BaseModel) -> [String] {
            shownList(model)?.rows.map(\.id) ?? []
        }

        /// "Load More" of the table, or of the board's column.
        private static func loadMore(_ model: BaseModel) async {
            if model.selectedView?.kind == .kanban {
                await model.loadMore(columnId: BaseKanbanColumn.noValueId)
            } else {
                await model.loadMoreTable()
            }
        }
    }
}

/// A field being typed in, which takes no "-", for the tests of held and kept inputs.
@Observable
private final class TypedField {
    var draft = BaseDraft()
    var phase = ScenePhase.active
}

private struct TypedFieldView: View {
    @Bindable var field: TypedField
    let model: BaseModel

    var body: some View {
        Color.clear
            .baseDraft($field.draft, focused: true, stored: model.row(id: "r1")?.cells["p1"]?.stringValue ?? "", model: model,
                       rowId: "r1", propertyId: "p1") {
                let isLink = model.base?.property(id: "p1")?.kind == .url
                return $0 == "-" ? .invalid(String(localized: "Not a number")) : .value(isLink ? BaseValue.url($0) : BaseValue.longText($0))
            }
            .environment(\.scenePhase, field.phase)
    }
}
