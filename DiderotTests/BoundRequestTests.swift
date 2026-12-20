import Foundation
import Synchronization
import Testing
import DocmostKit
@testable import Diderot

extension AppSessionRaceTests {
    /// Requests bound to the session they started in: after a switch they don't go out, and a 401 ends only theirs.
    @Suite struct BoundRequests: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// An editor engine still open after a switch to b asks for a fresh collab token for its page on a: it gets none,
        /// where it used to get b's token for a's socket.
        @Test func collabTokenOnlyForTheEnginesOwnSession() async throws {
            let session = try await sessionOnA()
            let owner = try #require(session.ready)
            await session.switchTo(StoredSession(serverURL: b, token: "b"))
            #expect(session.ready?.server.url == b)
            #expect(await WebDocumentEngine.collabToken(session: session, owner: owner) == nil)
            await removeCaches()
        }

        /// A request bound to a's session ends with 401 after the switch to b, e.g. because a's token was revoked meanwhile.
        @Test func lateUnauthorizedAnswerOfABoundRequestKeepsTheSwitch() async throws {
            let session = try await sessionOnA()
            let owner = try #require(session.ready)
            let other = StoredSession(serverURL: b, token: "b")
            _ = try? await session.perform(on: owner) { _ async throws -> Void in
                await session.switchTo(other)
                throw APIError.unauthorized(message: nil)
            }
            #expect(session.ready?.server.url == b)
            #expect(try store.loadAccounts().sessions.map(\.serverURL) == [b, a])
            await removeCaches()
        }

        /// Back in the app, a's server rejects its sign-in (401): a's session ends, or nothing does once the user has switched
        /// to b meanwhile.
        @Test(arguments: [false, true]) func unauthorizedRefreshEndsOnlyItsSession(switched: Bool) async throws {
            let session = try await sessionOnA()
            let other = StoredSession(serverURL: b, token: "b")
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/users/me" }
            StubURLProtocol.beforeNextAnswer.withLock {
                $0 = {
                    if switched { await session.switchTo(other) }
                    StubURLProtocol.status.withLock { $0 = 401 }
                    StubURLProtocol.body.withLock { $0 = #"{"statusCode": 401, "message": "Unauthorized"}"# }
                }
            }
            defer {
                StubURLProtocol.beforeNextAnswerFor.withLock { $0 = nil }
                StubURLProtocol.status.withLock { $0 = 200 }
                StubURLProtocol.body.withLock { $0 = nil }
            }
            await session.refreshCurrentUser()
            if switched {
                #expect(session.ready?.server.url == b)
                #expect(try store.loadAccounts().sessions.map(\.serverURL) == [b, a])
            } else {
                let signedOut = if case .signedOut(let server) = session.state { server.url == a } else { false }
                #expect(signedOut)
                #expect(try store.loadAccounts().sessions.map(\.serverURL) == [b])
            }
            await removeCaches()
        }

        /// The page's edits (`PageEdits`) go to the server the page loaded from and mark its space as changed; once a switch
        /// has replaced that session, nothing goes out: a write says so (`send(_:on:)`), a read ends without a word
        /// (`load(_:of:)`), and the session now current stays. A flow's second request took the user's note to b, and a
        /// list's later pages went out with the old client, where a 401 ended the session now current.
        @Test func pageEditsStayWithThePagesServer() async throws {
            let session = try await sessionOnA()
            let onA = try #require(session.ready)
            let page = try JSONDecoder().decode(Page.self, from: Data(#"{"id": "p1", "title": "Alt", "spaceId": "s1"}"#.utf8))
            let changes = ContentChanges()
            let edits = PageEdits(page: page, owner: onA, session: session, changes: changes)
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.body.withLock { $0 = #"{"data": {}}"# }
            defer { StubURLProtocol.body.withLock { $0 = nil } }
            try await edits.moveToTrash()
            #expect(StubURLProtocol.requests.withLock { $0 } == ["a.example.com/api/pages/delete"])
            #expect(changes.version == 1 && changes.lastChangedSpaceId == "s1")

            StubURLProtocol.body.withLock { $0 = nil }  // b's own answers for the switch
            await session.switchTo(StoredSession(serverURL: b, token: "b"))
            try #require(session.ready?.server.url == b)
            StubURLProtocol.requests.withLock { $0 = [] }
            await #expect(throws: SwitchedServer.self) { try await edits.restore() }
            await #expect(throws: CancellationError.self) { _ = try await edits.content(as: "markdown") }
            #expect(!StubURLProtocol.requests.withLock { $0 }.contains { $0.hasSuffix("/api/pages/restore") || $0.hasSuffix("/api/pages/info") })
            #expect(changes.version == 1)
            #expect(session.ready?.server.url == b, "the current session ended")
            await removeCaches()
        }

        /// Block views' requests go through the session the page showed with: its 401 ends that session, as the session's
        /// own requests' do. They went out with its bare client, and a 401 there ended nothing.
        @Test func blockViewsRequestThroughTheirSession() async throws {
            let session = try await sessionOnA()
            let context = RenderContext(session: session, pageId: "p")
            StubURLProtocol.status.withLock { $0 = 401 }
            StubURLProtocol.body.withLock { $0 = #"{"statusCode": 401, "message": "Unauthorized"}"# }
            await #expect(throws: APIError.self) { _ = try await context.send(Endpoints.Users.me) }
            StubURLProtocol.status.withLock { $0 = 200 }
            StubURLProtocol.body.withLock { $0 = nil }
            #expect(session.ready == nil, "a's 401 ended it")
            await removeCaches()
        }
    }
}
