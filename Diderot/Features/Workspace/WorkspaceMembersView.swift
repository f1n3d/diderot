import SwiftUI
import DocmostKit

/// The workspace's members. Admins invite people, change roles and deactivate or delete members, as in the web's settings.
/// On Docmost 0.98 a member opens their profile.
struct WorkspaceMembersView: View {
    @Environment(AppSession.self) private var session
    @State private var members = RemoteValue<[WorkspaceMember]>()
    @State private var invitations = RemoteValue<[WorkspaceInvitation]>()
    @State private var query = ""
    @State private var invites = false
    @State private var question: Question?
    @State private var toast: String?

    /// What is asked before it happens to a member.
    private struct Question {
        let member: WorkspaceMember
        let deletes: Bool
    }

    private var manages: Bool { session.ready?.managesWorkspace == true }

    var body: some View {
        AsyncContentView(state: members.state, retry: load) { members in
            let shown = members.filter { $0.matches(query) }
            let invited = (invitations.value ?? []).filter { query.isEmpty || $0.email.localizedCaseInsensitiveContains(query) }
            ThemedList {
                if case .failed = invitations.state {
                    Section("Pending Invitations") {
                        AsyncContentView(state: invitations.state, retry: load) { _ in }
                    }
                }
                if !invited.isEmpty {
                    Section("Pending Invitations") {
                        ForEach(invited) { invitation in
                            HStack(spacing: 10) {
                                InvitationRow(invitation: invitation)
                                menu(invitation)
                            }
                        }
                    }
                }
                Section {
                    ForEach(shown) { member in
                        HStack(spacing: 10) {
                            MemberLink(member: member) {
                                if member.deactivatedAt != nil {
                                    AccountStatusBadge(text: Text("Deactivated"), color: .orange)
                                } else if let role = member.role {
                                    RoleBadge(role: role)
                                }
                            }
                            if manages, canChange(member) { menu(member) }
                        }
                    }
                }
            }
            .refreshable { await load() }
            .overlay {
                if shown.isEmpty, invited.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search members")
        }
        .navigationTitle("Members")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            if manages {
                Button("Invite Members", systemImage: "person.badge.plus") { invites = true }
                    .disabled(members.value == nil || invitations.value == nil)
                    .accessibilityIdentifier("members-invite")
            }
        }
        .linkSheet(isPresented: $invites, onDismiss: { Task { await load() } }) {
            // The server renews an expired invitation, so that address may be invited again.
            let invited = (invitations.value ?? []).filter { ($0.expiresAt ?? .distantFuture) > .now }
            InviteSheet(known: Set(((members.value ?? []).compactMap(\.email) + invited.map(\.email)).map { $0.lowercased() }))
        }
        .toast($toast)
        .task { if members.value == nil { await load() } }
    }

    /// Nobody deactivates or deletes themselves, and only an owner changes an owner.
    private func canChange(_ member: WorkspaceMember) -> Bool {
        guard let user = session.ready?.currentUser.user else { return false }
        return member.id != user.id && (user.workspaceRole == .owner || member.role != WorkspaceRole.owner.rawValue)
    }

    private func menu(_ member: WorkspaceMember) -> some View {
        Menu {
            if member.deactivatedAt == nil {
                Picker("Role", selection: Binding { member.role } set: { role in
                    guard let role = role.flatMap(WorkspaceRole.init(rawValue:)) else { return }
                    change { Endpoints.Workspace.changeRole(userId: member.id, to: role) }
                }) {
                    RoleOptions()
                }
                Button("Deactivate…", systemImage: "person.slash") { question = Question(member: member, deletes: false) }
            } else {
                Button("Activate", systemImage: "person.badge.shield.checkmark") {
                    change { Endpoints.Workspace.activate(userId: member.id) }
                }
            }
            Button("Delete…", systemImage: "trash", role: .destructive) { question = Question(member: member, deletes: true) }
        } label: {
            MoreLabel()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("member-more-\(member.id)")
        // On the menu, not the list: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog(
            question?.deletes == true ? "Delete \(member.displayName)?" : "Deactivate \(member.displayName)?",
            isPresented: Binding(get: { question?.member.id == member.id }, set: { if !$0 { question = nil } }),
            titleVisibility: .visible, presenting: question
        ) { question in
            Button(question.deletes ? "Delete" : "Deactivate", role: .destructive) {
                change { question.deletes ? Endpoints.Workspace.delete(userId: member.id) : Endpoints.Workspace.deactivate(userId: member.id) }
            }
        } message: { question in
            Text(question.deletes ? "They lose their access for good. Their pages and comments stay."
                 : "They are signed out and can't sign in until someone activates them again. Their pages and comments stay.")
        }
    }

    private func menu(_ invitation: WorkspaceInvitation) -> some View {
        Menu {
            Button("Copy Link", systemImage: "link") { copyLink(of: invitation) }
            Button("Send Again", systemImage: "paperplane") {
                change(done: "Invitation sent") { Endpoints.Workspace.resendInvite(invitationId: invitation.id) }
            }
            Button("Revoke Invitation", systemImage: "trash", role: .destructive) {
                change { Endpoints.Workspace.revokeInvite(invitationId: invitation.id) }
            }
        } label: {
            MoreLabel()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("invitation-more-\(invitation.email)")
    }

    private func change(done: String.LocalizationValue? = nil, _ endpoint: @escaping () -> Endpoint<NoContent>) {
        guard let ready = session.ready else { return }
        Task {
            do {
                _ = try await session.send(endpoint(), on: ready)
                toast = done.map { String(localized: $0) }
            } catch {
                toast = error.userMessage
            }
            await load()
        }
    }

    private func copyLink(of invitation: WorkspaceInvitation) {
        guard let ready = session.ready else { return }
        Task {
            do {
                Pasteboard.copySecret(try await session.send(Endpoints.Workspace.inviteLink(invitationId: invitation.id), on: ready).inviteLink)
                toast = String(localized: "Link copied")
            } catch {
                toast = error.userMessage
            }
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        let manages = ready.managesWorkspace
        async let failedInvitations = manages ? invitations.load {
            try await Paginated.all { try await session.load(Endpoints.Workspace.invitations(cursor: $0), of: ready) }
        } : nil
        let failed = await members.load {
            try await Paginated.all { cursor in
                try await session.load(manages ? Endpoints.Workspace.allMembers(cursor: cursor)
                                       : Endpoints.Workspace.members(PaginationOptions(limit: 100, cursor: cursor)), of: ready)
            }
            .filter { $0.deletedAt == nil }
        }
        if let failed = await failedInvitations ?? failed { toast = failed.userMessage }
    }
}

extension WorkspaceMember {
    func matches(_ query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty || displayName.localizedCaseInsensitiveContains(needle) || email?.localizedCaseInsensitiveContains(needle) == true
    }
}

/// A person with their picture, name and email, or a group with its size, and a badge at the end.
struct MemberRow<Badge: View>: View {
    let member: WorkspaceMember
    @ViewBuilder let badge: Badge
    @Environment(AppSession.self) private var session

    var body: some View {
        HStack(spacing: 12) {
            if member.isGroup {
                Image(systemName: "person.3.fill").font(.caption).frame(width: 32, height: 32).background(.themeFill, in: Circle()).accessibilityHidden(true)
            } else {
                AvatarView(name: member.displayName, avatarUrl: member.avatarUrl, baseURL: session.server?.url)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName)
                if member.isGroup {
                    Text("\(member.memberCount ?? 0) members").font(.caption).foregroundStyle(.secondary)
                } else if let email = member.email {
                    Text(email).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            badge
        }
    }
}

/// `MemberRow` that opens the person's profile (Docmost 0.98).
struct MemberLink<Badge: View>: View {
    let member: WorkspaceMember
    @ViewBuilder let badge: Badge
    @Environment(AppSession.self) private var session

    var body: some View {
        let row = MemberRow(member: member) { badge }
        if session.ready?.hasDocmost098Features == true, !member.isGroup {
            NavigationLink(value: UserProfileRoute(userId: member.id, name: member.displayName)) { row }
                .accessibilityIdentifier("member-\(member.id)")
        } else {
            row
        }
    }
}

/// The "…" of a row's menu.
struct MoreLabel: View {
    var body: some View {
        Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).frame(width: 32, height: 32).contentShape(.rect)
    }
}

/// The roles the person may give: only an owner makes owners.
private struct RoleOptions: View {
    @Environment(AppSession.self) private var session

    var body: some View {
        ForEach(session.ready?.currentUser.user.workspaceRole == .owner ? [WorkspaceRole.owner, .admin, .member] : [.admin, .member], id: \.self) {
            Text($0.title).tag(Optional($0.rawValue))
        }
    }
}

private struct InvitationRow: View {
    let invitation: WorkspaceInvitation

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(invitation.email)
                if let end = invitation.expiresAt {
                    Text(end < .now ? "Expired" : "Expires \(end, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let role = invitation.role { RoleBadge(role: role) }
        }
    }
}

/// Invites people by email, with a role and groups.
private struct InviteSheet: View {
    /// Addresses of members and pending invitations: the server leaves them out without a word.
    let known: Set<String>
    @Environment(AppSession.self) private var session
    @State private var addresses = ""
    @State private var role: String? = WorkspaceRole.member.rawValue
    @State private var message = ""
    @State private var groups: [MemberGroup] = []
    @State private var chosen: Set<String> = []

    var body: some View {
        let emails = InviteAddresses.emails(in: addresses)
        ChangeSheet(title: "Invite", save: "Send", isComplete: !emails.isEmpty, send: { try await invite(emails) }) {
            Section {
                TextField("Email addresses", text: $addresses, axis: .vertical)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("invite-emails")
                Picker("Role", selection: $role) { RoleOptions() }
            } footer: {
                Text("Docmost emails each address a link to join. If it has no mail server, copy the link from the pending invitations.")
            }
            if !groups.isEmpty {
                Section("Groups") {
                    ForEach(groups) { group in
                        ChoiceRow(isChosen: chosen.contains(group.id)) { chosen.formSymmetricDifference([group.id]) } label: { Text(group.name) }
                    }
                }
            }
            if session.ready?.hasDocmost098Features == true {
                Section("Message") {
                    TextField("Optional", text: $message, axis: .vertical).lineLimit(3...6)
                }
            }
        }
        .task {
            guard let ready = session.ready else { return }
            // Without them the invitation goes out all the same.
            groups = (try? await Paginated.all { try await session.load(Endpoints.Groups.list(cursor: $0), of: ready) })?
                .filter { $0.isDefault != true } ?? []
        }
    }

    private func invite(_ emails: [String]) async throws {
        guard let ready = session.ready else { throw SwitchedServer() }
        if let there = emails.first(where: known.contains) { throw InviteAddresses.AlreadyThere(email: there) }
        let role = role.flatMap(WorkspaceRole.init(rawValue:)) ?? .member
        let note = message.trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try await session.send(Endpoints.Workspace.invite(emails: emails, role: role, groupIds: Array(chosen), message: note.isEmpty ? nil : note), on: ready)
    }
}

nonisolated enum InviteAddresses {
    struct AlreadyThere: LocalizedError {
        let email: String
        var errorDescription: String? { String(localized: "\(email) is a member or invited already.") }
    }

    /// The addresses in what was typed or pasted, separated by commas, semicolons, spaces or lines; empty while one of them
    /// is none yet.
    static func emails(in text: String) -> [String] {
        let parts = text.lowercased().split { $0.isWhitespace || ",;".contains($0) }.map(String.init)
        guard parts.allSatisfy({ $0.wholeMatch(of: /[^@]+@[^@]+\.[^@.]+/) != nil }) else { return [] }
        return parts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}

/// A row with a checkmark while it is chosen.
struct ChoiceRow<Label: View>: View {
    let isChosen: Bool
    let toggle: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: toggle) {
            HStack {
                label.foregroundStyle(Color.primary)
                Spacer()
                if isChosen { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .contentShape(.rect)
        }
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}
