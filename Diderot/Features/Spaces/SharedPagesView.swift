import SwiftUI
import UIKit
import DocmostKit

/// Every page shared publicly in the person's spaces, as the web's "Public sharing" settings list them: the server
/// leaves out pages they may not read, pages in the trash and spaces with sharing turned off.
struct SharedPagesView: View {
    @Environment(AppSession.self) private var session
    @Environment(SpacesStore.self) private var spaces
    @State private var shares = RemoteValue<[PageShare]>()
    @State private var managed: PageShare?
    @State private var stopCandidate: PageShare?
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: shares.state, retry: load) { shares in
            if shares.isEmpty {
                ContentUnavailableView("No shared pages", systemImage: "globe", description: Text("Pages shared publicly from your spaces show up here."))
            } else {
                ThemedList(shares) { share in
                    HStack(spacing: 10) {
                        NavigationLink(value: PageSelection(pageId: share.pageId)) { row(share) }
                            .accessibilityIdentifier("shared-\(share.pageId)")
                        menu(share)
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("Shared Pages")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toast($toast)
        .linkSheet(item: $managed, onDismiss: { Task { await load() } }) { share in
            SharePageSheet(page: share.listedPage, canEdit: canEdit(share), session: session)
        }
        // On every appearance: a page opened from here may have been shared or taken back there.
        .task { await load() }
    }

    private func row(_ share: PageShare) -> some View {
        HStack(spacing: 10) {
            PageIconView(icon: share.page?.icon, size: 22, isBase: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(share.listedPage.displayTitle).lineLimit(2)
                Text([share.space?.name, share.creator?.name, share.createdAt?.formatted(date: .abbreviated, time: .omitted)]
                    .compactMap(\.self).joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func menu(_ share: PageShare) -> some View {
        Menu {
            Button("Copy Link", systemImage: "link") { copyLink(share) }
            Button("Share…", systemImage: "square.and.arrow.up") { managed = share }
            if canEdit(share) {
                Button("Stop Sharing", systemImage: "trash", role: .destructive) { stopCandidate = share }
            }
        } label: {
            Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 32, height: 32).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("shared-more-\(share.pageId)")
        // On the menu, not the list: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog(
            "Stop sharing this page publicly?",
            isPresented: Binding(get: { stopCandidate?.id == share.id }, set: { if !$0 { stopCandidate = nil } }),
            titleVisibility: .visible
        ) {
            Button("Stop Sharing", role: .destructive) { Task { await stop(share) } }
        } message: {
            Text("The public link stops working at once, for subpages too. If you share the page again, it gets a new link.")
        }
    }

    /// The server has the last word: a page may be restricted to reading for someone who may edit its space.
    private func canEdit(_ share: PageShare) -> Bool {
        spaces.state.value?.first { $0.id == share.spaceId }.map { $0.role != .reader } ?? false
    }

    private func copyLink(_ share: PageShare) {
        guard let server = session.server?.url, let slugId = share.page?.slugId else { return }
        UIPasteboard.general.url = ContentLinkRouter.publicPageURL(server: server, shareKey: share.key, slugId: slugId)
        toast = String(localized: "Link copied")
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await shares.load {
            try await Paginated.all { cursor in
                try await session.load(Endpoints.Shares.list(PaginationOptions(limit: 100, cursor: cursor)), of: ready)
            }
        }
        if let failed { toast = failed.userMessage }
    }

    private func stop(_ share: PageShare) async {
        do {
            _ = try await session.send(Endpoints.Shares.delete(shareId: share.id))
        } catch {
            toast = error.userMessage
        }
        // Also after an error: the server may have taken it.
        await load()
    }
}

private extension PageShare {
    /// The page as the sheet takes it: the list names its space beside it.
    var listedPage: PageRef {
        PageRef(id: pageId, slugId: page?.slugId, title: page?.title, icon: page?.icon, spaceId: spaceId)
    }
}
