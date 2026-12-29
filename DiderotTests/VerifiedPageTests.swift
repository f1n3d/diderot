import Foundation
import Synchronization
import Testing
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    /// Verified and approved pages (license feature `page:verification`, Docmost 0.98): any edit takes the verification
    /// back, so such a page opens read-only and asks first, as the web does; the engine waits for the status, whose first
    /// sync would send unsent changes, and a title kept for later waits for "Edit".
    @Suite struct VerifiedPages: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// A lock makes the page read-only, after the reasons that already held; an unknown status waits, one the server
        /// didn't say pauses editing, no lock edits.
        @Test func lockedPagesOpenReadOnly() throws {
            let editable = try Self.page(canEdit: true)
            let readable = try Self.page(canEdit: false)
            func reason(_ verification: PageLoader.Verification, of page: Page? = nil, offline: Bool = false, newer: String? = nil)
                -> DocumentModel.ReadOnlyReason? {
                PageLoader.readOnlyReason(of: page ?? editable, isOffline: offline, newerServerVersion: newer, verification: verification)
            }
            #expect(reason(.open) == nil)
            #expect(reason(.locked(.approved)) == .verified(.approved))
            #expect(reason(.unknown) == .checkingVerification)
            #expect(reason(.unavailable) == .verificationUnavailable)
            #expect(reason(.unavailable, offline: true) == .offline)
            #expect(reason(.locked(.verified), of: readable) == .noPermission)
            #expect(reason(.locked(.verified), offline: true) == .offline)
            #expect(reason(.unknown, newer: "0.99.0") == .newerServer("0.99.0"))
        }

        /// A held connect asks the server before its changes go: a reconnect always, the first connect without an answer
        /// of the last 5 s.
        @Test func heldConnectsAskFirst() {
            let now = Date(timeIntervalSince1970: 1_000_000)
            let first = EngineHold(open: 1, connect: 1), again = EngineHold(open: 1, connect: 2)
            #expect(!VerifiedPage.asksFirst(first, answeredAt: now.addingTimeInterval(-2), now: now))
            #expect(VerifiedPage.asksFirst(first, answeredAt: now.addingTimeInterval(-6), now: now))
            #expect(VerifiedPage.asksFirst(first, answeredAt: nil, now: now))
            #expect(VerifiedPage.asksFirst(again, answeredAt: now, now: now))
        }

        /// With the license feature the status comes from the server, at each opening; a server without enterprise code
        /// (404) has none. One that fails otherwise gives no answer, not one kept from before: as on the web, the page then
        /// waits for one before it edits (`PageLoader.Verification.unavailable`).
        @Test func statusComesFromTheServer() async throws {
            let (session, loader) = try await licensed(["page:verification"])
            defer { resetStub() }
            let page = try Self.page(canEdit: true)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"status": "in_approval", "type": "qms"}}"# }
            #expect(await loader.verification(of: page)?.lock == .inApproval)

            StubURLProtocol.status.withLock { $0 = 500 }
            StubURLProtocol.body.withLock { $0 = #"{"statusCode": 500, "message": "Internal server error"}"# }
            #expect(await loader.verification(of: page) == nil)

            StubURLProtocol.status.withLock { $0 = 404 }
            StubURLProtocol.body.withLock { $0 = #"{"statusCode": 404, "message": "Cannot POST /api/pages/verification-info"}"# }
            #expect(await loader.verification(of: page)?.status == "none")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A title kept while the server was out of reach takes a verification back as any rename does: a verified page's
        /// waits for "Edit" on the page (`consented`, with the lock the person edits through), and goes where the page has
        /// no lock.
        @Test func keptTitleOfAVerifiedPageWaitsForEdit() async throws {
            let (session, _) = try await licensed(["page:verification"])
            defer {
                resetStub()
                UnsentChanges.removeAll(server: a)
            }
            await session.keepUnsentTitle("Neu", pageId: "p1", spaceId: "s1")
            // One answer for the verification and the rename alike.
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "p1", "title": "Neu", "status": "verified"}}"# }
            StubURLProtocol.requests.withLock { $0 = [] }
            #expect(await session.sendUnsentTitles().spaces.isEmpty)
            #expect(await session.unsentTitle(pageId: "p1") == "Neu")
            #expect(StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/verification-info"))
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/update"))
            // "Edit" through another lock (the page was approved instead) doesn't count.
            #expect(await session.sendUnsentTitles(consented: ["p1": .approved]).spaces.isEmpty)
            #expect(await session.sendUnsentTitles(consented: ["p1": .verified]).spaces == ["s1"])
            #expect(await session.unsentTitle(pageId: "p1") == nil)

            await session.keepUnsentTitle("Zwei", pageId: "p1", spaceId: "s1")
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "p1", "title": "Zwei", "status": "invalidated"}}"# }
            #expect(await session.sendUnsentTitles().spaces == ["s1"])
            #expect(await session.unsentTitle(pageId: "p1") == nil)
            await removeCaches()
        }

        /// After an offline start the kept titles wait for the server's license and version, not the saved ones: a server
        /// upgraded to Docmost 0.98 with `page:verification` meanwhile has a verified page's title wait for "Edit". The
        /// saved ones had no verification, and the rename took it back.
        @Test func keptTitleAfterAnOfflineStartWaitsForTheServersLicense() async throws {
            let session = try await offlineSessionOnA()
            defer {
                resetStub()
                UnsentChanges.removeAll(server: a)
            }
            try #require(session.ready?.entitlements.has("page:verification") == false)
            await session.keepUnsentTitle("Neu", pageId: "p1", spaceId: "s1")
            // One answer for users/me, workspace/entitlements, version, the verification and the rename alike.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"user": {"id": "u1", "email": "u1@example.com"}, "workspace": {"id": "w1", "name": "Docs"}, "currentVersion": "0.98.0", "tier": "enterprise", "features": ["page:verification"], "id": "p1", "title": "Neu", "status": "verified"}}"#
            }
            StubURLProtocol.requests.withLock { $0 = [] }
            #expect(await session.sendUnsentTitles().spaces.isEmpty)
            #expect(await session.unsentTitle(pageId: "p1") == "Neu")
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/update"))
            await removeCaches()
        }

        /// "Edit" chosen while the app sends kept titles on its own (back in the app, a slow server) sends the page's title
        /// once that send is done. The page's send used to be dropped meanwhile, and the app's own skips a verified page:
        /// the title stayed on the device for as long as the page was open, which said it goes once the server answers.
        @Test(.timeLimit(.minutes(1))) func keptTitleGoesAfterEditWhileTheAppSendsItsOwn() async throws {
            let (session, _) = try await licensed(["page:verification"])
            let (released, release) = AsyncStream<Void>.makeStream()
            defer {
                release.finish()
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = nil }
                resetStub()
                UnsentChanges.removeAll(server: a)
            }
            await session.keepUnsentTitle("Neu", pageId: "p1", spaceId: "s1")
            // One answer for the verification and the rename alike.
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "p1", "title": "Neu", "status": "verified"}}"# }
            // The app's send waits for the page's verification.
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/pages/verification-info" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { for await _ in released {} } }
            let appsOwn = Task { await session.sendUnsentTitles() }
            while StubURLProtocol.beforeNextAnswer.withLock({ $0 != nil }) { try await Task.sleep(for: .milliseconds(10)) }

            let edit = PageTitleEdit()
            var reports: [String] = []
            let page = try Self.page(canEdit: true)
            let afterEdit = Task {
                await edit.showUnsent(of: page, consented: .verified, typing: { false }, isOffline: { false },
                                      session: session, changes: ContentChanges()) { reports.append($0) }
            }
            // Shown as not sent: the page's send has then come to the app's, which still waits.
            while edit.unsent == nil { try await Task.sleep(for: .milliseconds(10)) }
            release.finish()
            #expect(await appsOwn.value.spaces.isEmpty, "the app's own send skips the verified page")
            #expect(await afterEdit.value, "the page's send went after it")
            #expect(edit.unsent == nil && reports.isEmpty)
            #expect(await session.unsentTitle(pageId: "p1") == nil)
            await removeCaches()
        }

        /// The evening before, on Docmost 0.97, a verified page's title waited for the server (`UnsentEdits`); overnight it
        /// came back as 0.98, and iOS kept the app in memory. Back in the app, the title goes only once the license and
        /// version that returning asks for have come, and so waits for "Edit": whether it is sent before the question
        /// (the main view's task runs first) or while the question's answers wait (`whileAnswersWait`).
        @Test(arguments: [false, true])
        func keptTitleWaitsForTheLicenseAndVersionAskedFor(whileAnswersWait: Bool) async throws {
            let (session, _) = try await licensed(["page:verification"], version: "0.97.0")
            defer {
                resetStub()
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                UnsentChanges.removeAll(server: a)
            }
            try #require(session.ready.map(PageLoader.checksVerification) == false)
            await session.keepUnsentTitle("Neu", pageId: "p1", spaceId: "s1")
            session.licenseAndVersionInterval = .zero
            // One answer for the user, license, version, verification and rename alike.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"user": {"id": "u1", "email": "u1@example.com"}, "workspace": {"id": "w1", "name": "Docs"}, "currentVersion": "0.98.0", "tier": "enterprise", "features": ["page:verification"], "id": "p1", "title": "Neu", "status": "verified"}}"#
            }
            StubURLProtocol.requests.withLock { $0 = [] }
            let sent: Bool
            if whileAnswersWait {
                let titles = Mutex<Task<Bool, Never>?>(nil)
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/version" }
                StubURLProtocol.beforeNextAnswer.withLock {
                    $0 = {
                        titles.withLock { $0 = Task { @MainActor in !(await session.sendUnsentTitles().spaces.isEmpty) } }
                        // The titles' task reads the session before the version answers.
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                await session.refreshCurrentUser()
                sent = try await #require(titles.withLock { $0 }).value
            } else {
                sent = !(await session.sendUnsentTitles().spaces.isEmpty)
            }
            #expect(!sent)
            #expect(session.ready.map(PageLoader.checksVerification) == true)
            #expect(await session.unsentTitle(pageId: "p1") == "Neu")
            #expect(StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/verification-info"))
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/update"))
            await removeCaches()
        }

        /// Back in the app, a page loads while the license and version that returning asks for still wait for their
        /// answers: its editor is built by them (`readyOnceAnswered`). Found to be Docmost 0.98 with page verification, it
        /// holds the page's changes until the page's verification is known. Built from the session as it was, it never
        /// held, nor on its reconnects, and its kept changes took a verification back without asking.
        @Test func pageLoadedWhileTheLicenseAndVersionAreAskedForHolds() async throws {
            let (session, _) = try await licensed(["page:verification"], version: "0.97.0")
            defer {
                resetStub()
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
            }
            session.licenseAndVersionInterval = .zero
            StubURLProtocol.body.withLock { $0 = Self.licensed098 }
            let loading = Mutex<Task<ReadySession?, Never>?>(nil)
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/version" }
            StubURLProtocol.beforeNextAnswer.withLock {
                $0 = {
                    loading.withLock { $0 = Task { @MainActor in await session.readyOnceAnswered() } }
                    // The page's load asks for the session before the version answers.
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            await session.refreshCurrentUser()
            let loaded = try #require(loading.withLock { $0 })
            let owner = try #require(await loaded.value)
            #expect(PageLoader.checksVerification(on: owner))
            let model = PageLoader(pageId: "p1", owner: owner, session: session)
                .model(for: try Self.page(canEdit: true), unsent: nil, isOffline: false, verification: .open, notices: AppNotices(), changes: ContentChanges())
            #expect(model?.engine?.holdsChanges == true)
            await removeCaches()
        }

        /// A server that answers the user but not the license (overloaded, or a VPN that drops) doesn't keep a page that
        /// loads meanwhile empty until the requests' timeout (30 s): it waits at most `startDeadline` for the answer, then
        /// loads in the session as it is.
        @Test(.timeLimit(.minutes(1))) func pageWaitsForTheLicenseAndVersionAtMostTheDeadline() async throws {
            let (session, _) = try await licensed(["page:verification"], version: "0.97.0")
            let (released, release) = AsyncStream<Void>.makeStream()
            defer {
                release.finish()
                resetStub()
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                StubURLProtocol.beforeNextAnswer.withLock { $0 = nil }
            }
            session.licenseAndVersionInterval = .zero
            session.startDeadline = .milliseconds(300)
            StubURLProtocol.body.withLock { $0 = Self.licensed098 }
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/workspace/entitlements" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { for await _ in released {} } }
            let returned = Task { await session.refreshCurrentUser() }
            while StubURLProtocol.beforeNextAnswer.withLock({ $0 != nil }) { try await Task.sleep(for: .milliseconds(10)) }
            // The license answers after 30 s, or once the page went on without it.
            let answers = Task {
                try? await Task.sleep(for: .seconds(30))
                release.finish()
            }
            let start = ContinuousClock.now
            let owner = try #require(await session.readyOnceAnswered())
            #expect(start.duration(to: .now) < .seconds(15))
            #expect(owner.serverVersion == "0.97.0")
            answers.cancel()
            await answers.value
            await returned.value
            #expect(session.ready.map(PageLoader.checksVerification) == true)
            await removeCaches()
        }

        /// An editor opened before returning to the app found the check turned on (a Docmost upgrade, a license change) is
        /// built again as the page loads again, also where the page has no lock: an engine reads only when it opens whether
        /// it holds the page's changes, so this one would never hold, not on a reconnect after someone verified the page.
        /// One that holds stays when the check turns off: it lets each connect's changes go at once.
        @Test func editorOpenedWithoutTheCheckIsBuiltAgain() async throws {
            let (session, before) = try await licensed(["page:verification"], version: "0.97.0")
            defer { resetStub() }
            let page = try Self.page(canEdit: true)
            func model(by loader: PageLoader) -> DocumentModel? {
                loader.model(for: page, unsent: nil, isOffline: false, verification: .open, notices: AppNotices(), changes: ContentChanges())
            }
            let opened = try #require(model(by: before))
            #expect(PageLoader.keepsEditor(of: opened, for: page, verification: .open, on: before.owner))
            session.licenseAndVersionInterval = .zero
            StubURLProtocol.body.withLock { $0 = Self.licensed098 }
            await session.refreshCurrentUser()
            let after = try #require(session.ready)
            try #require(PageLoader.checksVerification(on: after))
            #expect(!PageLoader.keepsEditor(of: opened, for: page, verification: .open, on: after))
            let rebuilt = try #require(model(by: PageLoader(pageId: "p1", owner: after, session: session)))
            #expect(rebuilt.engine?.holdsChanges == true)
            #expect(PageLoader.keepsEditor(of: rebuilt, for: page, verification: .open, on: after))
            #expect(PageLoader.keepsEditor(of: rebuilt, for: page, verification: .open, on: before.owner))
            await removeCaches()
        }

        /// An editor that lost the right to edit is read-only for good, so the page, loaded again with the right back, gets
        /// a new one: it stayed read-only until it was closed and opened, also after pulling down.
        @Test func editorThatLostTheRightToEditIsBuiltAgain() async throws {
            let (session, loader) = try await licensed(["bases"])
            defer { resetStub() }
            let page = try Self.page(canEdit: true)
            let model = try #require(loader.model(for: page, unsent: nil, isOffline: false, verification: .open, notices: AppNotices(), changes: ContentChanges()))
            #expect(PageLoader.keepsEditor(of: model, for: page, verification: .open, on: loader.owner))
            model.engine?.onFailure?(.readOnly)
            #expect(!PageLoader.keepsEditor(of: model, for: page, verification: .open, on: loader.owner))
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// A verified page's banner names changes only while the device keeps some: a reconnect's sync alone counted as one.
        @Test func onlyKeptChangesWait() async throws {
            let (session, loader) = try await licensed(["page:verification"])
            defer {
                resetStub()
                UnsentChanges.removeAll(server: a)
            }
            let page = try Self.page(canEdit: true), store = loader.owner.unsentChanges
            #expect(await !PageLoader.keepsChanges(of: page, in: store))
            try await store.writeData(Data([1]), key: CacheKey.unsentChanges(page.id))
            #expect(await PageLoader.keepsChanges(of: page, in: store))
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// One answer for the user, license and version alike: Docmost 0.98 with page verification licensed.
        private static let licensed098 = #"{"data": {"user": {"id": "u1", "email": "u1@example.com"}, "workspace": {"id": "w1", "name": "Docs"}, "currentVersion": "0.98.0", "tier": "enterprise", "features": ["page:verification"]}}"#

        /// Without the license feature nothing is asked, nor on Docmost 0.97, whose edits kept a verification and whose
        /// web didn't ask: every page edits as before.
        @Test(arguments: [(["bases"], "0.98.0"), (["page:verification"], "0.97.0")])
        func nothingAskedWithoutTheLock(features: [String], version: String) async throws {
            let (session, loader) = try await licensed(features, version: version)
            defer { resetStub() }
            StubURLProtocol.requests.withLock { $0 = [] }
            #expect(await loader.verification(of: try Self.page(canEdit: true))?.status == "none")
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains("a.example.com/api/pages/verification-info"))
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        /// Signed in to a on Docmost `version` with `features` in the license; the loader of page p1.
        /// What a page just fetched shows where its editor can't take it: a copy with own unsent changes only until the server
        /// has a later state, and so with a document an engine left. Without an end, pulling down showed the old copy for good.
        @Test func aFetchedPageShowsAnOlderCopyOnlyUntilTheServersIsNewer() async throws {
            let (session, loader) = try await licensed(["bases"])
            defer {
                resetStub()
                UnsentChanges.removeAll(server: a)
                LiveDocuments.removeAll()
            }
            func doc(_ text: String) -> PMNode {
                PMNode(type: "doc", content: [PMNode(type: "paragraph", content: [PMNode(type: "text", text: text)])])
            }
            func shown(updated: TimeInterval) async throws -> String? {
                let date = Date.now.addingTimeInterval(updated + loader.owner.client.serverClockOffset).ISO8601Format()
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let page = try decoder.decode(Page.self, from: Data(#"""
                    {"id": "p1", "updatedAt": "\#(date)", "content": {"type": "doc", "content": [{"type": "paragraph", "content": [{"type": "text", "text": "Server"}]}]}}
                    """#.utf8))
                return await loader.document(of: page)?.plainText
            }
            #expect(try await shown(updated: -60) == "Server")
            try await loader.owner.unsentChanges.write(doc("Unsent"), key: CacheKey.unsentDocument("p1"))
            #expect(try await shown(updated: -60) == "Unsent")
            #expect(try await shown(updated: 60) == "Server")
            LiveDocuments.store(doc("Live"), for: "p1", owner: LiveDocuments.Owner(loader.owner), at: .now.addingTimeInterval(-30))
            #expect(try await shown(updated: -60) == "Live")
            #expect(try await shown(updated: -10) == "Unsent")
            withExtendedLifetime(session) {}
            await removeCaches()
        }

        private func licensed(_ features: [String], version: String = "0.98.0") async throws -> (AppSession, PageLoader) {
            let quoted = features.map { "\"\($0)\"" }.joined(separator: ", ")
            // One answer for users/me, workspace/entitlements and version alike.
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"user": {"id": "u1", "email": "u1@example.com"}, "workspace": {"id": "w1", "name": "Docs"}, "currentVersion": "\#(version)", "tier": "enterprise", "features": [\#(quoted)]}}"#
            }
            let session = try await sessionOnA()
            StubURLProtocol.body.withLock { $0 = nil }
            let ready = try #require(session.ready)
            try #require(ready.entitlements.has(features[0]) && ready.serverVersion == version)
            return (session, PageLoader(pageId: "p1", owner: ready, session: session))
        }

        private func resetStub() {
            StubURLProtocol.status.withLock { $0 = 200 }
            StubURLProtocol.body.withLock { $0 = nil }
        }

        private static func page(canEdit: Bool) throws -> Page {
            try JSONDecoder().decode(Page.self, from: Data(#"{"id": "p1", "slugId": "Ab12", "title": "Freigabe", "spaceId": "s1", "permissions": {"canEdit": \#(canEdit)}}"#.utf8))
        }
    }
}
