import SwiftUI
import DocmostKit

/// The workspace's deleted spaces (Docmost 0.98): its admins restore them or delete them for good.
struct DeletedSpacesView: View {
    @Environment(AppSession.self) private var session
    @Environment(SpacesStore.self) private var store
    @State private var spaces = RemoteValue<[Space]>()
    @State private var deleting: Space?
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: spaces.state, retry: load) { spaces in
            if spaces.isEmpty {
                ContentUnavailableView("No deleted spaces", systemImage: "trash")
            } else {
                ThemedList(spaces) { space in
                    HStack(spacing: 12) {
                        SpaceLogoView(space: space, baseURL: session.server?.url)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(space.name)
                            if let deletedAt = space.deletedAt {
                                Text("Deleted \(deletedAt, format: .relative(presentation: .named))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Menu {
                            Button("Restore Space", systemImage: "arrow.uturn.backward") {
                                change(Endpoints.Spaces.restore(spaceId: space.id), done: "Space restored")
                            }
                            Button("Delete Permanently…", systemImage: "trash.slash", role: .destructive) { deleting = space }
                        } label: {
                            MoreLabel()
                        }
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("deleted-space-more-\(space.slug)")
                    }
                    .confirmsDeletion(of: space, isPresented: Binding(get: { deleting?.id == space.id }, set: { if !$0 { deleting = nil } }), permanently: true) {
                        change(Endpoints.Spaces.deletePermanently(spaceId: space.id), done: "Space deleted")
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle("Deleted Spaces")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toast($toast)
        .task { await load() }
    }

    private func change(_ endpoint: Endpoint<NoContent>, done: String.LocalizationValue) {
        guard let ready = session.ready else { return }
        Task {
            do {
                _ = try await session.send(endpoint, on: ready)
                toast = String(localized: done)
                await store.load()
            } catch {
                toast = error.userMessage
            }
            await load()
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await spaces.load {
            try await Paginated.all { try await session.load(Endpoints.Spaces.trash(cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }
}
