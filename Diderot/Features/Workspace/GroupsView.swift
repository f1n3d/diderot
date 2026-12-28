import SwiftUI
import DocmostKit

/// The workspace's groups. Admins make, change and delete them.
struct GroupsView: View {
    @Environment(AppSession.self) private var session
    @State private var groups = RemoteValue<[MemberGroup]>()
    @State private var creates = false
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: groups.state, retry: load) { groups in
            ThemedList(groups) { group in
                NavigationLink(value: HomeRoute.group(group)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name)
                        Text("\(group.memberCount ?? 0) members").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityIdentifier("group-\(group.name)")
            }
            .refreshable { await load() }
        }
        .navigationTitle("Groups")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if session.ready?.managesWorkspace == true {
                Button("New Group", systemImage: "plus") { creates = true }
                    .accessibilityIdentifier("group-new")
            }
        }
        .linkSheet(isPresented: $creates, onDismiss: { Task { await load() } }) {
            GroupSheet(group: nil) { _ in }
        }
        .toast($toast)
        // On every appearance: a group opened from here may have changed there.
        .task { await load() }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await groups.load {
            try await Paginated.all { try await session.load(Endpoints.Groups.list(cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }
}

/// A group's members. The default group holds everyone and can't be changed.
struct GroupView: View {
    @State var group: MemberGroup
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var members = RemoteValue<[WorkspaceMember]>()
    @State private var sheet: Sheet?
    @State private var asksToDelete = false
    @State private var toast: String?

    private enum Sheet: Identifiable {
        case edit, add
        var id: Self { self }
    }

    private var manages: Bool { session.ready?.managesWorkspace == true && group.isDefault != true }

    var body: some View {
        AsyncContentView(state: members.state, retry: load) { members in
            ThemedList {
                if let description = group.description, !description.isEmpty {
                    Section { Text(description) }
                }
                Section {
                    ForEach(members) { member in
                        HStack(spacing: 10) {
                            MemberLink(member: member) {}
                            if manages {
                                Menu {
                                    Button("Remove from Group", systemImage: "person.badge.minus", role: .destructive) { remove(member) }
                                } label: {
                                    MoreLabel()
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("group-member-more-\(member.id)")
                            }
                        }
                    }
                } footer: {
                    if members.isEmpty { Text("This group has no members yet.") }
                }
            }
            .refreshable { await load() }
        }
        .navigationTitle(group.name)
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if manages {
                Button("Add Members", systemImage: "person.badge.plus") { sheet = .add }
                    .accessibilityIdentifier("group-add")
                Menu {
                    Button("Edit Group", systemImage: "pencil") { sheet = .edit }
                    Button("Delete Group…", systemImage: "trash", role: .destructive) { asksToDelete = true }
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .accessibilityIdentifier("group-more")
                .confirmationDialog("Delete the group \(group.name)?", isPresented: $asksToDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { delete() }
                } message: {
                    Text("Its members lose the access they have only through it.")
                }
            }
        }
        .linkSheet(item: $sheet, onDismiss: { Task { await load() } }) { sheet in
            switch sheet {
            case .edit: GroupSheet(group: group) { group = $0 }
            case .add: AddToGroupSheet(group: group, present: Set((members.value ?? []).map(\.id)))
            }
        }
        .toast($toast)
        .task { if members.value == nil { await load() } }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await members.load {
            try await Paginated.all { try await session.load(Endpoints.Groups.members(groupId: group.id, cursor: $0), of: ready) }
        }
        if let failed { toast = failed.userMessage }
    }

    private func remove(_ member: WorkspaceMember) {
        guard let ready = session.ready else { return }
        Task {
            do {
                _ = try await session.send(Endpoints.Groups.remove(userId: member.id, from: group.id), on: ready)
            } catch {
                toast = error.userMessage
            }
            await load()
        }
    }

    private func delete() {
        guard let ready = session.ready else { return }
        Task {
            do {
                _ = try await session.send(Endpoints.Groups.delete(groupId: group.id), on: ready)
                dismiss()
            } catch {
                toast = error.userMessage
            }
        }
    }
}

/// Makes a group, or changes the name and description of `group`.
private struct GroupSheet: View {
    let group: MemberGroup?
    let saved: (MemberGroup) -> Void
    @Environment(AppSession.self) private var session
    @State private var name = ""
    @State private var description = ""

    var body: some View {
        let name = name.trimmingCharacters(in: .whitespaces)
        // The server wants two characters at least.
        ChangeSheet(title: group == nil ? "New Group" : "Group", isComplete: name.count >= 2) {
            guard let ready = session.ready else { throw SwitchedServer() }
            let endpoint = if let group {
                Endpoints.Groups.update(groupId: group.id, name: name, description: description)
            } else {
                Endpoints.Groups.create(name: name, description: description)
            }
            var answer = try await session.send(endpoint, on: ready)
            // Docmost keeps an emptied description but answers with the old one.
            answer.description = description
            saved(answer)
        } fields: {
            Section {
                TextField("Name", text: $name).accessibilityIdentifier("group-name")
                TextField("Description", text: $description, axis: .vertical).lineLimit(1...4)
            }
        }
        .onAppear {
            self.name = group?.name ?? ""
            description = group?.description ?? ""
        }
    }
}

private struct AddToGroupSheet: View {
    let group: MemberGroup
    /// Ids of those in it already.
    let present: Set<String>
    @Environment(AppSession.self) private var session
    @State private var chosen: Set<String> = []

    var body: some View {
        ChangeSheet(title: "Members", save: "Add", isComplete: !chosen.isEmpty) {
            guard let ready = session.ready else { throw SwitchedServer() }
            // The server takes 50 at a time.
            for start in stride(from: 0, to: chosen.count, by: 50) {
                _ = try await session.send(Endpoints.Groups.add(userIds: Array(chosen.sorted().dropFirst(start).prefix(50)), to: group.id), on: ready)
            }
        } fields: {
            MemberChoices(present: present, people: $chosen)
        }
    }
}

/// The workspace's people, and its groups where `groups` takes them, to choose from; those in `present` are left out.
struct MemberChoices: View {
    let present: Set<String>
    @Binding var people: Set<String>
    /// Set where groups can be chosen too.
    var groups: Binding<Set<String>>?
    @Environment(AppSession.self) private var session
    @State private var allPeople = RemoteValue<[WorkspaceMember]>()
    @State private var allGroups = RemoteValue<[MemberGroup]>()
    @State private var query = ""

    var body: some View {
        Section { TextField(groups == nil ? "Search members" : "Search members and groups", text: $query).autocorrectionDisabled() }
        if let groups {
            Section("Groups") {
                AsyncContentView(state: allGroups.state, layout: .inline(padding: 8), retry: loadGroups) { all in
                    ForEach(all.filter { !present.contains($0.id) && $0.matches(query) }) { group in
                        ChoiceRow(isChosen: groups.wrappedValue.contains(group.id)) { groups.wrappedValue.formSymmetricDifference([group.id]) } label: { Text(group.name) }
                            .accessibilityIdentifier("choose-group-\(group.id)")
                    }
                }
            }
            .task { await loadGroups() }
        }
        Section("Members") {
            AsyncContentView(state: allPeople.state, layout: .inline(padding: 8), retry: loadPeople) { all in
                ForEach(all.filter { !present.contains($0.id) && $0.matches(query) }) { member in
                    ChoiceRow(isChosen: people.contains(member.id)) { people.formSymmetricDifference([member.id]) } label: {
                        MemberRow(member: member) {}
                    }
                    .accessibilityIdentifier("choose-\(member.id)")
                }
            }
        }
        .task { await loadPeople() }
    }

    private func loadGroups() async {
        guard let ready = session.ready else { return }
        await allGroups.load {
            try await Paginated.all { try await session.load(Endpoints.Groups.list(cursor: $0), of: ready) }
        }
    }

    private func loadPeople() async {
        guard let ready = session.ready else { return }
        await allPeople.load {
            try await Paginated.all { cursor in
                try await session.load(Endpoints.Workspace.members(PaginationOptions(limit: 100, cursor: cursor)), of: ready)
            }
        }
    }
}

private extension MemberGroup {
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || name.localizedCaseInsensitiveContains(needle)
    }
}
