import SwiftUI
import DocmostKit

struct SpaceMembersRoute: Hashable {
    let spaceId: String
    /// Whether the person may change them.
    let isManaged: Bool
}

/// The people and groups with access to a space; its admins add and remove them and change their rights.
struct SpaceMembersView: View {
    let route: SpaceMembersRoute
    @Environment(AppSession.self) private var session
    @State private var members = RemoteValue<[WorkspaceMember]>()
    @State private var query = ""
    @State private var adds = false
    @State private var removing: WorkspaceMember?
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: members.state, retry: load) { members in
            let shown = members.filter { $0.matches(query) }
            ThemedList(shown) { member in
                HStack(spacing: 10) {
                    MemberLink(member: member) {
                        if let role = member.role.flatMap(SpaceRole.init(rawValue:)) {
                            Text(role.title).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if route.isManaged { menu(member) }
                }
            }
            .refreshable { await load() }
            .overlay { if shown.isEmpty { ContentUnavailableView.search(text: query) } }
            .searchable(text: $query, prompt: "Search members")
        }
        .navigationTitle("Members")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if route.isManaged {
                Button("Add Members", systemImage: "person.badge.plus") { adds = true }
                    .disabled(members.value == nil)
                    .accessibilityIdentifier("space-members-add")
            }
        }
        .linkSheet(isPresented: $adds, onDismiss: { Task { await load() } }) {
            AddToSpaceSheet(spaceId: route.spaceId, present: Set((members.value ?? []).map(\.id)))
        }
        .toast($toast)
        .task { if members.value == nil { await load() } }
    }

    private func menu(_ member: WorkspaceMember) -> some View {
        Menu {
            Picker("Role", selection: Binding { member.role } set: { role in
                guard let role = role.flatMap(SpaceRole.init(rawValue:)) else { return }
                change(Endpoints.Spaces.changeRole(spaceId: route.spaceId, of: member, to: role))
            }) {
                SpaceRoleOptions()
            }
            Button("Remove from Space…", systemImage: "person.badge.minus", role: .destructive) { removing = member }
        } label: {
            MoreLabel()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("space-member-more-\(member.id)")
        // On the menu, not the list: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog("Remove “\(member.displayName)”?", isPresented: Binding(get: { removing?.id == member.id }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible) {
            Button("Remove", role: .destructive) { change(Endpoints.Spaces.remove(member, spaceId: route.spaceId)) }
        } message: {
            Text("Access given another way, through a group or directly, stays.")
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
        let failed = await members.load {
            try await Paginated.all { try await session.load(Endpoints.Spaces.members(spaceId: route.spaceId, cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }
}

private struct SpaceRoleOptions: View {
    var body: some View {
        ForEach([SpaceRole.admin, .writer, .reader], id: \.self) { Text($0.title).tag(Optional($0.rawValue)) }
    }
}

private struct AddToSpaceSheet: View {
    let spaceId: String
    /// Ids of the people and groups in it already.
    let present: Set<String>
    @Environment(AppSession.self) private var session
    @State private var people: Set<String> = []
    @State private var groups: Set<String> = []
    @State private var role: String? = SpaceRole.writer.rawValue

    var body: some View {
        ChangeSheet(title: "Members", save: "Add", isComplete: !people.isEmpty || !groups.isEmpty) {
            guard let ready = session.ready else { throw SwitchedServer() }
            let role = role.flatMap(SpaceRole.init(rawValue:)) ?? .writer
            // The server takes 25 of each at a time.
            for start in stride(from: 0, to: max(people.count, groups.count), by: 25) {
                _ = try await session.send(Endpoints.Spaces.addMembers(
                    spaceId: spaceId, userIds: Array(people.sorted().dropFirst(start).prefix(25)),
                    groupIds: Array(groups.sorted().dropFirst(start).prefix(25)), role: role), on: ready)
            }
        } fields: {
            Section { Picker("Role", selection: $role) { SpaceRoleOptions() } }
            MemberChoices(present: present, people: $people, groups: $groups)
        }
    }
}
