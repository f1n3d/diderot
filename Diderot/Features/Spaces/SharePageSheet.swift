import SwiftUI
import UIKit
import DocmostKit

/// A page's links: the one for people who sign in, and the public one, which people who may edit the page turn on and
/// off. Not for databases: their public page shows only the title (Docmost 0.98.2).
struct SharePageSheet: View {
    let page: PageRef
    let canEdit: Bool
    @Environment(AppSession.self) private var session
    @Environment(SpacesStore.self) private var spaces
    @Environment(OfflineMonitor.self) private var offline
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: PageSharing
    @State private var confirmsStop = false
    @State private var toast: String?

    init(page: PageRef, canEdit: Bool, session: AppSession) {
        self.page = page
        self.canEdit = canEdit
        _sharing = State(initialValue: PageSharing(page: page, session: session))
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                if let server = session.server?.url, let slugId = page.slugId {
                    Section {
                        ShareLink(item: ContentLinkRouter.webPageURL(server: server, slugId: slugId)) {
                            Label("Share Link", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("share-members")
                    } header: {
                        Text("For Members")
                    } footer: {
                        Text("Opens after signing in, for people who may read this page.")
                    }
                }
                let offReason = SharePolicy.offReason(workspace: session.ready?.currentUser.workspace,
                                                      space: spaces.state.value?.first { $0.id == page.spaceId })
                Section {
                    if offReason != nil {
                        Toggle("Public on the Web", isOn: .constant(false)).disabled(true)
                    } else {
                        publicRows
                    }
                } footer: {
                    if let text = offReason ?? footer { Text(text) }
                }
                FormErrorSection(message: sharing.errorMessage)
            }
            .navigationTitle("Share")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(sharing.pending != nil) }
            }
        }
        // Closed meanwhile, a failed "Stop Sharing" would leave the page public without a word.
        .interactiveDismissDisabled(sharing.pending != nil)
        .task { await sharing.load() }
        // An admin may have turned sharing off or on for the space since the app loaded it.
        .task { await spaces.load() }
        .toast($toast)
    }

    @ViewBuilder
    private var publicRows: some View {
        switch sharing.state {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity)
        case .failed(let error):
            Label(error.userMessage, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            Button("Try Again") { Task { await sharing.load() } }
        case .loaded:
            Group {
                Toggle("Public on the Web", isOn: Binding { sharing.settings.isPublic } set: { isOn in
                    if isOn { change { $0.isPublic = true } } else { confirmsStop = true }
                })
                .accessibilityIdentifier("share-public")
                .confirmationDialog("Stop sharing this page publicly?", isPresented: $confirmsStop, titleVisibility: .visible) {
                    Button("Stop Sharing", role: .destructive) { change { $0.isPublic = false } }
                } message: {
                    Text("The public link stops working at once, for subpages too. If you share the page again, it gets a new link.")
                }
                if sharing.settings.isPublic, sharing.sharedAbove == nil {
                    Toggle("Include subpages", isOn: Binding { sharing.settings.includeSubPages } set: { isOn in change { $0.includeSubPages = isOn } })
                        .accessibilityIdentifier("share-subpages")
                    Toggle("Allow search engines", isOn: Binding { sharing.settings.searchIndexing } set: { isOn in change { $0.searchIndexing = isOn } })
                        .accessibilityIdentifier("share-search")
                }
            }
            .disabled(!canEdit || sharing.sharedAbove != nil || sharing.pending != nil || offline.isOffline)
            if let url = sharing.publicURL {
                Button("Copy Link", systemImage: "link") {
                    UIPasteboard.general.url = url
                    toast = String(localized: "Link copied")
                }
                .accessibilityIdentifier("share-copy")
                ShareLink(item: url) { Label("Share Link", systemImage: "square.and.arrow.up") }
                Link(destination: url) { Label("Open in Browser", systemImage: "safari") }
            }
        }
    }

    private var footer: String? {
        guard let status = sharing.state.value else { return nil }
        if let above = sharing.sharedAbove {
            return String(localized: "Public because “\(above.sharedPage?.displayTitle ?? "")” is shared with its subpages.")
        }
        if !status.opens {
            return String(localized: "The public link doesn't open now: access to this page is restricted, or public sharing is turned off.")
        }
        return canEdit ? String(localized: "Anyone with the link can read a public page without signing in.")
            : String(localized: "Only people who may edit this page can change this.")
    }

    private func change(_ edit: (inout PageSharing.Settings) -> Void) {
        var wanted = sharing.settings
        edit(&wanted)
        Task { await sharing.change(to: wanted) }
    }
}
