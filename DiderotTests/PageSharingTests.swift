import Foundation
import Testing
import DocmostKit
@testable import Diderot

/// Public sharing turned off by an admin: the workspace's setting before the space's.
struct SharePolicyTests {
    @Test func workspaceComesBeforeSpace() throws {
        let off: JSONValue = ["sharing": ["disabled": true]], on: JSONValue = ["sharing": ["disabled": false]]
        let workspaceOff = String(localized: "Public sharing is turned off for the whole workspace.")
        #expect(try SharePolicy.offReason(workspace: workspace(off), space: space(off)) == workspaceOff)
        #expect(try SharePolicy.offReason(workspace: workspace(on), space: space(off)) == String(localized: "Public sharing is turned off for this space."))
        #expect(try SharePolicy.offReason(workspace: workspace(on), space: space(nil)) == nil)
        #expect(SharePolicy.offReason(workspace: nil, space: nil) == nil)
    }

    private func workspace(_ settings: JSONValue?) throws -> Workspace {
        try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(["id": "w", "name": "W", "settings": settings ?? .null] as JSONValue))
    }

    private func space(_ settings: JSONValue?) throws -> Space {
        try JSONDecoder().decode(Space.self, from: JSONEncoder().encode(["id": "s", "name": "S", "slug": "s", "settings": settings ?? .null] as JSONValue))
    }
}

extension AppSessionRaceTests {
    /// The share sheet's status and changes (`PageSharing`).
    @Suite struct Sharing: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())
        let page = PageRef(id: "p1", slugId: "plan", title: "Plan", spaceId: "s1")
        nonisolated private static let notShared = #"{"success": true, "status": 200}"#

        nonisolated private static func share(of pageId: String, subpages: Bool = false) -> String {
            #"{"data": {"id": "s1", "key": "k1", "pageId": "\#(pageId)", "includeSubPages": \#(subpages), "searchIndexing": false, "sharedPage": {"id": "\#(pageId)", "title": "Top"}}}"#
        }

        /// From the request for `path` on, the server answers `body`; `then` can set what comes after that request.
        nonisolated private static func answer(_ body: String, status: Int = 200, from path: String, then: (@Sendable () -> Void)? = nil) {
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/shares/\(path)" }
            StubURLProtocol.beforeNextAnswer.withLock {
                $0 = {
                    StubURLProtocol.body.withLock { $0 = body }
                    StubURLProtocol.status.withLock { $0 = status }
                    then?()
                }
            }
        }

        private func sharing(answering body: String) async throws -> PageSharing {
            let session = try await sessionOnA()
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.body.withLock { $0 = body }
            return PageSharing(page: page, session: session)
        }

        private func sent(_ path: String) throws -> JSONValue {
            let body = try #require(StubURLProtocol.bodies.withLock { $0["a.example.com/api/shares/\(path)"] }, "nothing went to shares/\(path)")
            return try JSONDecoder().decode(JSONValue.self, from: body)
        }

        private func isRequested(_ path: String) -> Bool {
            StubURLProtocol.requests.withLock { $0.contains("a.example.com/api/shares/\(path)") }
        }

        /// A page that isn't shared: the server answers without data. Sharing it shares only itself, off for search
        /// engines, and its public address shows.
        @Test func sharingAPageSharesOnlyIt() async throws {
            let sharing = try await sharing(answering: Self.notShared)
            await sharing.load()
            #expect(sharing.settings == PageSharing.Settings() && sharing.publicURL == nil)

            Self.answer(Self.share(of: "p1"), from: "create")
            var wanted = sharing.settings
            wanted.isPublic = true
            await sharing.change(to: wanted)
            #expect(try sent("create") == ["pageId": "p1", "includeSubPages": false, "searchIndexing": false])
            #expect(sharing.settings.isPublic && sharing.errorMessage == nil)
            #expect(sharing.publicURL?.absoluteString == "https://a.example.com/share/k1/p/plan")
        }

        /// Only the switch that changed goes out: the other could bring back what someone else turned off since the sheet
        /// opened. Turning it off deletes the share, and the server is asked what holds then.
        @Test func changesAndTheEndGoToTheShare() async throws {
            let sharing = try await sharing(answering: Self.share(of: "p1"))
            await sharing.load()
            Self.answer(Self.share(of: "p1", subpages: true), from: "update")
            var wanted = sharing.settings
            wanted.includeSubPages = true
            await sharing.change(to: wanted)
            #expect(try sent("update") == ["shareId": "s1", "includeSubPages": true])
            #expect(sharing.settings.includeSubPages)

            Self.answer(Self.notShared, from: "delete")
            wanted.isPublic = false
            await sharing.change(to: wanted)
            #expect(try sent("delete") == ["shareId": "s1"])
            #expect(!sharing.settings.isPublic && sharing.publicURL == nil)
        }

        /// Public through a page above: the link shows, and nothing here changes that page's share.
        @Test func theShareOfAPageAboveIsLeftAlone() async throws {
            let sharing = try await sharing(answering: Self.share(of: "p0", subpages: true))
            await sharing.load()
            #expect(sharing.sharedAbove?.sharedPage?.title == "Top" && sharing.publicURL != nil)
            await sharing.change(to: PageSharing.Settings())
            #expect(!isRequested("delete") && sharing.settings.isPublic)
        }

        /// Ended from the list of shared pages, a page can still be public through one above it: that is said.
        @Test func aPageCanStayPublicThroughOneAbove() async throws {
            let sharing = try await sharing(answering: Self.share(of: "p1"))
            await sharing.load()
            #expect(sharing.notice == nil)
            Self.answer(Self.share(of: "p0", subpages: true), from: "delete")
            await sharing.change(to: PageSharing.Settings())
            #expect(try sent("delete") == ["shareId": "s1"])
            #expect(sharing.notice?.contains("Top") == true && sharing.errorMessage == nil)
        }

        /// The list still names a share that ended elsewhere: ending it again shares nothing anew.
        @Test func endingAShareThatIsGoneSharesNothing() async throws {
            let sharing = try await sharing(answering: Self.notShared)
            await sharing.load()
            await sharing.change(to: PageSharing.Settings())
            #expect(!isRequested("create") && !isRequested("delete") && !sharing.settings.isPublic)
        }

        /// A restricted page isn't public, though `shares/for-page` names a share: one from above counts as none, its
        /// own stays, without a link that opens nothing.
        @Test(arguments: ["p0", "p1"]) func aRestrictedPageShowsNoLink(sharedPage: String) async throws {
            let sharing = try await sharing(answering: Self.share(of: sharedPage, subpages: true))
            Self.answer(#"{"message": "Shared page not found", "error": "Not Found", "statusCode": 404}"#, status: 404, from: "page-info")
            await sharing.load()
            #expect(sharing.publicURL == nil && sharing.sharedAbove == nil)
            #expect(sharing.settings.isPublic == (sharedPage == "p1") && (sharing.notice != nil) == (sharedPage == "p1"))
        }

        /// A change the server refuses says why, and the switch goes back.
        @Test func aRefusalSaysWhy() async throws {
            let sharing = try await sharing(answering: Self.notShared)
            await sharing.load()
            Self.answer(#"{"message": "Cannot share a restricted page", "error": "Bad Request", "statusCode": 400}"#, status: 400, from: "create") {
                Self.answer(Self.notShared, from: "for-page")
            }
            await sharing.change(to: PageSharing.Settings(isPublic: true))
            #expect(sharing.errorMessage == "Cannot share a restricted page" && !sharing.settings.isPublic)
        }

        /// No answer to a change: the page may be public by now, so the sheet shows the error, not "off".
        @Test func anUnansweredChangeIsntOff() async throws {
            let sharing = try await sharing(answering: Self.notShared)
            await sharing.load()
            StubURLProtocol.failure.withLock { $0 = URLError(.timedOut).afterSending() }
            await sharing.change(to: PageSharing.Settings(isPublic: true))
            guard case .failed = sharing.state else {
                Issue.record("The sheet still shows a status: \(sharing.state)")
                return
            }
            #expect(sharing.errorMessage == nil && sharing.pending == nil)
        }
    }
}
