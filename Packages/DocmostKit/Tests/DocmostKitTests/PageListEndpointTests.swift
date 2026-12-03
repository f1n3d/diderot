import Foundation
import Testing
@testable import DocmostKit

/// Docmost 0.98.1's page lists: the blocks' filters as the server takes them, and its answers (taken from a 0.98.1
/// instance on December 3, 2026).
struct PageListEndpointTests {
    /// Empty lists stay out, as the web leaves them; `spaceIds` only with the scope `spaces`, as the server answers no
    /// pages when they come with another scope.
    @Test func recentlyUpdatedBody() throws {
        let endpoint = Endpoints.Pages.recentlyUpdated(RecentlyUpdatedQuery(limit: 5, spaceIds: ["s2"], labels: ["a"], match: .all),
                                                       spaceId: "s1")
        #expect(endpoint.path == "pages/recently-updated")
        let current = try body(of: endpoint)
        #expect(current["spaceId"] == "s1")
        #expect(current["scope"] == "current")
        #expect(current["spaceIds"] == nil)
        #expect(current["excludeSpaceIds"] == nil)
        #expect(current["labels"] == ["a"])
        #expect(current["match"] == "all")
        #expect(current["limit"] == 5)

        let spaces = try body(of: Endpoints.Pages.recentlyUpdated(RecentlyUpdatedQuery(scope: .spaces, spaceIds: ["s2"]), spaceId: "s1"))
        #expect(spaces["spaceIds"] == ["s2"])
    }

    @Test func queryPagesBody() throws {
        let query = PagesByLabelQuery(labels: ["a"], scope: .workspace, spaceIds: ["s2"], sortBy: .createdAt, ascending: false,
                                      excludesCurrentPage: true, showsLabels: true)
        let endpoint = Endpoints.Labels.queryPages(query, pageId: "p1")
        #expect(endpoint.path == "labels/query-pages")
        let onPage = try body(of: endpoint)
        #expect(onPage["labels"] == ["a"])
        #expect(onPage["scope"] == "workspace")
        #expect(onPage["spaceIds"] == nil)
        #expect(onPage["pageId"] == "p1")
        #expect(onPage["sortBy"] == "createdAt")
        #expect(onPage["sortDirection"] == "desc")
        #expect(onPage["excludeCurrentPage"] == true)
        #expect(onPage["showLabels"] == true)

        let withoutPage = try body(of: Endpoints.Labels.queryPages(query, pageId: nil))
        #expect(withoutPage["pageId"] == nil)
        #expect(withoutPage["excludeCurrentPage"] == nil)
    }

    @Test func answers() throws {
        let recent = #"""
        [{"id": "p1", "slugId": "NLzZ1HBNmr", "title": "Editor-Test", "icon": null, "isBase": false,
          "updatedAt": "2026-12-03T19:23:12.745Z", "spaceSlug": "demo", "spaceName": "Demo", "lastEditorName": "Dev Admin",
          "lastEditorAvatarUrl": null}]
        """#
        let pages = try JSONDecoding.makeDecoder().decode([RecentlyUpdatedPage].self, from: Data(recent.utf8))
        #expect(pages.first?.lastEditorName == "Dev Admin")
        #expect(pages.first?.spaceName == "Demo")
        #expect(pages.first?.updatedAt != nil)

        let labeled = #"""
        {"items": [{"id": "p2", "slugId": "x", "title": null, "icon": "📄", "isBase": true,
                    "createdAt": "2026-12-01T08:00:00.000Z", "space": {"id": "s1", "name": "Demo", "slug": "demo", "archivedAt": null},
                    "labels": ["a", "b"]}]}
        """#
        let items = try JSONDecoding.makeDecoder().decode(LabeledPages.self, from: Data(labeled.utf8)).items
        #expect(items.first?.space?.name == "Demo")
        #expect(items.first?.labels == ["a", "b"])
        #expect(items.first?.createdAt != nil)
        #expect(items.first?.updatedAt == nil)
    }
}
