import SwiftUI
import DocmostKit

/// The pages someone vouches for (license feature `page:verification`), from every space the person may read.
struct VerifiedPagesView: View {
    @Environment(AppSession.self) private var session
    @State private var pages = RemoteValue<[PageVerification.Listed]>()
    @State private var query = ""
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: pages.state, retry: load) { pages in
            let shown = pages.filter { query.isEmpty || PageTitle.display($0.pageTitle).localizedCaseInsensitiveContains(query) }
            ThemedList(shown) { page in
                NavigationLink(value: PageSelection(pageId: page.pageId)) { row(page) }
                    .accessibilityIdentifier("verified-\(page.pageId)")
            }
            .refreshable { await load() }
            .overlay {
                if pages.isEmpty {
                    ContentUnavailableView("No verified pages", systemImage: "checkmark.seal",
                                           description: Text("Pages with a verification show up here, with those that need a review."))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search pages")
        }
        .navigationTitle("Verified Pages")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toast($toast)
        // On every appearance: a page opened from here may have been edited, which takes its verification back.
        .task { await load() }
    }

    private func row(_ page: PageVerification.Listed) -> some View {
        HStack(spacing: 10) {
            PageIconView(icon: page.pageIcon, size: 22, isBase: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(PageTitle.display(page.pageTitle)).lineLimit(2)
                Text(([page.spaceName] + (page.verifiers ?? []).map(\.name)).compactMap(\.self).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if let status = page.status {
                VStack(alignment: .trailing, spacing: 2) {
                    AccountStatusBadge(text: Text(VerifiedPage.status(status)), color: Self.color(status))
                    if let expiresAt = page.expiresAt {
                        Text("until \(expiresAt, format: .dateTime.day().month().year())").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private static func color(_ status: String) -> Color {
        switch status {
        case "verified", "approved": .green
        case "expired", "obsolete": .red
        case "expiring", "invalidated", "in_approval": .orange
        default: .gray
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await pages.load {
            try await Paginated.all { try await session.load(Endpoints.Pages.verifications(cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }
}
