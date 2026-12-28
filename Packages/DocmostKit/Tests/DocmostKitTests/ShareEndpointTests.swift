import Foundation
import Testing
@testable import DocmostKit

/// Public sharing as Docmost answered it on a dev instance (0.96 to 0.98.2, December 28, 2026).
struct ShareEndpointTests {
    @Test func bodiesNameThePageOrTheShare() throws {
        #expect(Endpoints.Shares.forPage(pageId: "p1").path == "shares/for-page")
        #expect(try body(of: Endpoints.Shares.forPage(pageId: "p1")) == ["pageId": "p1"])

        let create = Endpoints.Shares.create(pageId: "p1", includeSubPages: false, searchIndexing: false)
        #expect(create.path == "shares/create")
        #expect(try body(of: create) == ["pageId": "p1", "includeSubPages": false, "searchIndexing": false])

        let update = Endpoints.Shares.update(shareId: "s1", includeSubPages: true)
        #expect(update.path == "shares/update")
        #expect(try body(of: update) == ["shareId": "s1", "includeSubPages": true], "the other switch stays as the server has it")

        #expect(Endpoints.Shares.delete(shareId: "s1").path == "shares/delete")
        #expect(try body(of: Endpoints.Shares.delete(shareId: "s1")) == ["shareId": "s1"])
    }

    /// Whether a page is public is asked as its readers ask: a token could show more than they see.
    @Test func thePublicPageIsAskedForSignedOut() {
        #expect(!Endpoints.Shares.publicPage(pageId: "p1").requiresAuth)
    }

    /// `shares/for-page` of a subpage names the page above it that is shared; `shares/create` answers without that page.
    @Test func answersDecode() throws {
        let above = #"{"id": "s1", "key": "0ei0ejpjlc", "includeSubPages": true, "searchIndexing": false, "pageId": "p0", "creatorId": "u1", "spaceId": "sp1", "workspaceId": "w1", "createdAt": "2026-12-28T09:16:43.737Z", "level": 1, "sharedPage": {"id": "p0", "slugId": "dAWvuGx5yG", "title": "Fixtures", "icon": "🧪"}}"#
        let share = try JSONDecoding.makeDecoder().decode(PageShare.self, from: Data(above.utf8))
        #expect(share.key == "0ei0ejpjlc" && share.pageId == "p0" && share.includeSubPages == true)
        #expect(share.sharedPage?.title == "Fixtures")
        let created = #"{"id": "s2", "key": "4d982l3v2s", "pageId": "p1", "includeSubPages": false, "searchIndexing": false, "deletedAt": null}"#
        #expect(try JSONDecoding.makeDecoder().decode(PageShare.self, from: Data(created.utf8)).sharedPage == nil)
    }

    /// `shares` names the page, its space and who shared it beside each share (0.98.2).
    @Test func theListDecodes() throws {
        #expect(Endpoints.Shares.list().path == "shares")
        let answer = #"{"items": [{"id": "s1", "key": "6hwu4mo0cb", "pageId": "p1", "includeSubPages": false, "searchIndexing": true, "creatorId": "u1", "spaceId": "sp1", "workspaceId": "w1", "createdAt": "2026-12-28T09:57:08.477Z", "updatedAt": "2026-12-28T09:57:08.477Z", "deletedAt": null, "page": {"id": "p1", "title": "Handbook", "slugId": "OA4uahxgzP", "icon": null}, "space": {"id": "sp1", "name": "Demo", "slug": "demo", "userRole": "admin"}, "creator": {"id": "u1", "name": "Dev Admin", "avatarUrl": null}}], "meta": {"limit": 1, "hasNextPage": false, "hasPrevPage": false, "nextCursor": null, "prevCursor": null}}"#
        let share = try #require(try JSONDecoding.makeDecoder().decode(Paginated<PageShare>.self, from: Data(answer.utf8)).items.first)
        #expect(share.page?.slugId == "OA4uahxgzP" && share.space?.name == "Demo" && share.creator?.name == "Dev Admin")
        #expect(share.spaceId == "sp1" && share.createdAt != nil)
    }
}
