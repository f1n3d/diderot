import SwiftUI
import DocmostKit

/// API keys (license feature `api:keys`): the person's own, or for admins everyone's with the rule who may make some.
struct APIKeysView: View {
    let ofEveryone: Bool
    @Environment(AppSession.self) private var session
    @State private var keys = RemoteValue<[APIKey]>()
    @State private var creates = false
    @State private var renaming: APIKey?
    @State private var name = ""
    @State private var revoking: APIKey?
    @State private var toast: String?

    /// Where only admins may make keys, a member's still work and can be revoked.
    private var mayCreate: Bool {
        guard let ready = session.ready else { return false }
        return ready.managesWorkspace || !ready.currentUser.workspace.isOn(.restrictApiToAdmins)
    }

    var body: some View {
        AsyncContentView(state: keys.state, retry: load) { keys in
            ThemedList {
                if ofEveryone {
                    Section {
                        WorkspaceSwitchRow("Only Admins Create Keys", .restrictApiToAdmins, report: { toast = $0 })
                    } footer: {
                        Text("Keys that members have already keep working.")
                    }
                }
                Section {
                    ForEach(keys) { key in
                        HStack(spacing: 10) {
                            APIKeyRow(key: key, namesCreator: ofEveryone)
                            Spacer(minLength: 0)
                            menu(key)
                        }
                    }
                    if keys.isEmpty { Text("No API keys").foregroundStyle(.secondary) }
                } footer: {
                    Text(mayCreate ? "With an API key, another program uses Docmost as the person who created it."
                         : "Only admins may create API keys in this workspace.")
                }
            }
            .refreshable { await load() }
        }
        .navigationTitle("API Keys")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if mayCreate {
                Button("New API Key", systemImage: "plus") { creates = true }
                    .accessibilityIdentifier("api-key-new")
            }
        }
        .linkSheet(isPresented: $creates, onDismiss: { Task { await load() } }) { NewAPIKeySheet() }
        .alert("Name", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { key in
            TextField("Name", text: $name)
            Button("Save") { change(Endpoints.APIKeys.rename(id: key.id, to: name.trimmingCharacters(in: .whitespaces))) }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .toast($toast)
        .task { if keys.value == nil { await load() } }
    }

    private func menu(_ key: APIKey) -> some View {
        Menu {
            Button("Rename", systemImage: "pencil") {
                name = key.name
                renaming = key
            }
            Button("Revoke…", systemImage: "trash", role: .destructive) { revoking = key }
        } label: {
            MoreLabel()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("api-key-more-\(key.name)")
        // On the menu, not the list: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog("Revoke “\(key.name)”?", isPresented: Binding(get: { revoking?.id == key.id }, set: { if !$0 { revoking = nil } }),
                            titleVisibility: .visible) {
            Button("Revoke", role: .destructive) { change(Endpoints.APIKeys.revoke(id: key.id)) }
        } message: {
            Text("Programs that use this key lose their access at once.")
        }
    }

    private func change(_ endpoint: Endpoint<NoContent>) {
        guard let ready = session.ready else { return }
        Task {
            do { _ = try await session.send(endpoint, on: ready) } catch { toast = error.userMessage }
            await load()
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await keys.load {
            try await Paginated.all { try await session.load(Endpoints.APIKeys.list(ofEveryone: ofEveryone, cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }
}

private struct APIKeyRow: View {
    let key: APIKey
    let namesCreator: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key.name)
            if namesCreator, let creator = key.creator?.name { Text(creator).font(.caption).foregroundStyle(.secondary) }
            Group {
                if let expiresAt = key.expiresAt {
                    if expiresAt < .now {
                        Text("Expired").foregroundStyle(.red)
                    } else {
                        Text("Valid until \(expiresAt, format: .dateTime.day().month().year())")
                    }
                }
                if key.isReadOnly { Text("Read Only") }
                if let lastUsedAt = key.lastUsedAt {
                    Text("Last used \(lastUsedAt, format: .relative(presentation: .named))")
                } else {
                    Text("Never used")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct NewAPIKeySheet: View {
    @Environment(AppSession.self) private var session
    @State private var name = ""
    @State private var readOnly = false
    @State private var days: Int? = 30
    @State private var date = Date.now.addingTimeInterval(30 * 86_400)
    @State private var created: APIKey?

    var body: some View {
        if let token = created?.token {
            NewAPIKeyView(token: token)
        } else {
            ChangeSheet(title: "New API Key", save: "Create", isComplete: !name.trimmingCharacters(in: .whitespaces).isEmpty, closes: false) {
                guard let ready = session.ready else { throw SwitchedServer() }
                let expiresAt = days.map { Date.now.addingTimeInterval(Double($0) * 86_400) } ?? date
                created = try await session.send(
                    Endpoints.APIKeys.create(name: name.trimmingCharacters(in: .whitespaces), expiresAt: expiresAt, readOnly: readOnly), on: ready)
            } fields: {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("api-key-name")
                }
                Section {
                    if session.ready?.hasDocmost098Features == true {
                        Picker("Access", selection: $readOnly) {
                            Text("Read and Write").tag(false)
                            Text("Read Only").tag(true)
                        }
                    }
                    Picker("Valid For", selection: $days) {
                        ForEach([30, 60, 90, 365], id: \.self) { days in
                            Text(Duration.seconds(days * 86_400).formatted(.units(allowed: [.days], width: .wide))).tag(Optional(days))
                        }
                        Text("Until a Date").tag(Int?.none)
                    }
                    if days == nil {
                        DatePicker("Valid Until", selection: $date, in: Self.dates, displayedComponents: .date)
                    }
                }
            }
        }
    }

    /// Three years at most, by the server's rule; a day less, as its clock may be behind.
    private static var dates: ClosedRange<Date> {
        let now = Date.now
        return now.addingTimeInterval(3600)...(Calendar.current.date(byAdding: DateComponents(year: 3, day: -1), to: now) ?? now.addingTimeInterval(86_400))
    }
}

/// The new key, which the server names only once.
private struct NewAPIKeyView: View {
    let token: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    // Not selectable: the system's "Copy" would pass `Pasteboard.copySecret` by.
                    Text(token).font(.footnote.monospaced())
                        .accessibilityIdentifier("api-key-token")
                        .modifier(HiddenWhileInactive())
                } footer: {
                    Text("Keep this key in a safe place. It isn't shown again.")
                }
                Section {
                    Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copySecret(token) }
                    ShareLink(item: token) { Label("Share…", systemImage: "square.and.arrow.up") }
                }
            }
            .navigationTitle("New API Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("api-key-done")
                }
            }
        }
        .interactiveDismissDisabled()
    }
}
