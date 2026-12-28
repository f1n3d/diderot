import SwiftUI
import DocmostKit

/// Light/dark/system: stored locally, applied by the root view.
enum AppearanceSetting: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

/// Toolbar workspace pill; its menu holds the workspace, account and server actions.
struct WorkspaceMenu: View {
    @Environment(AppSession.self) private var session
    @Environment(SpacesStore.self) private var spaces
    @Environment(ReaderNavigation.self) private var navigation
    @Environment(\.openURL) private var openURL
    @AppStorage(AppearanceSetting.key) private var appearance = AppearanceSetting.system
    @State private var showsSettings = false
    @State private var showsOpenLink = false
    @State private var createsPersonalSpace = false
    @State private var personalSpaceName = ""
    @State private var personalSpaceError: String?

    var body: some View {
        Menu {
            if let ready = session.ready {
                Section(ready.currentUser.workspace.name) {
                    NavigationLink(value: HomeRoute.members) {
                        Label("Members", systemImage: "person.2")
                    }
                    NavigationLink(value: HomeRoute.shared) {
                        Label("Shared Pages", systemImage: "globe")
                    }
                    Button("Workspace Settings", systemImage: "gearshape") {
                        openURL(ready.server.url.appending(path: "settings/workspace"))
                    }
                }
                Section(ready.currentUser.user.displayName) {
                    NavigationLink(value: HomeRoute.profile) {
                        Label("My Profile", systemImage: "person.crop.circle")
                    }
                    if let personal = spaces.state.value?.first(where: { $0.isPersonal(of: ready.currentUser.user) }) {
                        NavigationLink(value: SpaceRoute(spaceId: personal.id)) {
                            Label("Personal Space", systemImage: "person")
                        }
                    } else if spaces.state.value != nil, ready.allowsPersonalSpaces {
                        Button("Create Personal Space…", systemImage: "person.badge.plus") {
                            personalSpaceName = ready.currentUser.user.displayName
                            createsPersonalSpace = true
                        }
                    }
                    Button("Settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                    Button("Open Link…", systemImage: "link") { showsOpenLink = true }
                    Picker(selection: $appearance) {
                        ForEach(AppearanceSetting.allCases) { setting in
                            Text(setting.title).tag(setting)
                        }
                    } label: {
                        Label("Appearance", systemImage: "circle.lefthalf.filled")
                    }
                    .pickerStyle(.menu)
                }
            }
            // Saved sign-ins, the current one checked.
            Section("Servers") {
                Picker("Server", selection: serverSelection) {
                    ForEach(session.accounts) { account in
                        Text(label(for: account)).tag(Optional(account.id))
                    }
                }
                .pickerStyle(.inline)
                Button("Add Server…", systemImage: "plus") { session.beginAddingServer() }
            }
            Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                Task { await session.signOut() }
            }
            .accessibilityIdentifier("sign-out")
        } label: {
            HStack(spacing: 6) {
                WorkspaceLogoView(size: 22)
                Text(session.ready?.currentUser.workspace.name ?? "Docmost")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("Workspace menu")
        .accessibilityIdentifier("workspace-menu")
        .linkSheet(isPresented: $showsSettings) { SettingsView() }
        .linkSheet(isPresented: $showsOpenLink) { OpenLinkSheet() }
        .alert("Create Personal Space", isPresented: $createsPersonalSpace) {
            TextField("Name", text: $personalSpaceName)
            Button("Create") { Task { await createPersonalSpace() } }
                // The server wants two characters at least.
                .disabled(personalSpaceName.trimmingCharacters(in: .whitespaces).count < 2)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A space of your own, which only you see until you add someone.")
        }
        .alert("Create Personal Space", isPresented: Binding { personalSpaceError != nil } set: { if !$0 { personalSpaceError = nil } }) {
        } message: {
            Text(personalSpaceError ?? "")
        }
    }

    private func createPersonalSpace() async {
        guard let ready = session.ready else { return }
        do {
            let space = try await session.send(Endpoints.Spaces.createPersonal(name: personalSpaceName.trimmingCharacters(in: .whitespaces)), on: ready)
            navigation.path.append(SpaceRoute(spaceId: space.id))
            await spaces.load()
        } catch {
            // A server that answers too late may have made it all the same: then the menu leads there.
            await spaces.load()
            personalSpaceError = error.userMessage
        }
    }

    private var serverSelection: Binding<String?> {
        Binding(
            get: { session.accounts.first(where: session.isCurrent)?.id },
            set: { id in
                guard let account = session.accounts.first(where: { $0.id == id }) else { return }
                Task { await session.switchTo(account) }
            }
        )
    }

    /// Workspace name, plus the host when several workspaces share the name.
    private func label(for account: StoredSession) -> String {
        let ambiguous = session.accounts.filter { $0.displayName == account.displayName }.count > 1
        return ambiguous ? "\(account.displayName) (\(account.host))" : account.displayName
    }
}

/// Workspace logo or initial.
struct WorkspaceLogoView: View {
    @Environment(AppSession.self) private var session
    var size: CGFloat = 24

    var body: some View {
        let workspace = session.ready?.currentUser.workspace
        RemoteThumbnail(url: session.server.flatMap { ImageURL.resolve(workspace?.logo, kind: .workspaceIcon, baseURL: $0.url) },
                        server: session.server?.url, size: size,
                        shape: RoundedRectangle(cornerRadius: size * 0.3)) { initial(workspace?.name ?? "D") }
    }

    private func initial(_ name: String) -> some View {
        RoundedRectangle(cornerRadius: size * 0.3)
            .fill(Color.accentColor)
            .frame(width: size, height: size)
            .overlay {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.55, weight: .bold))
                    .foregroundStyle(Color.onAccent)
            }
            .accessibilityHidden(true)
    }
}

/// The user's own profile, changed in `AccountView`. On Docmost 0.98 with the own recent pages and
/// spaces below, as the web's profile page shows them.
struct ProfileView: View {
    @Environment(AppSession.self) private var session
    @State private var activity: UserProfileModel?
    @State private var editsAccount = false

    var body: some View {
        if let ready = session.ready {
            let user = ready.currentUser.user
            ThemedList {
                Section {
                    HStack(spacing: 16) {
                        AvatarView(name: user.displayName, avatarUrl: user.avatarUrl, baseURL: ready.server.url, size: 64)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.displayName).font(.title3.weight(.semibold))
                            Text(user.email).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section {
                    LabeledContent("Role", value: String(localized: user.workspaceRole.title))
                    LabeledContent("Workspace", value: ready.currentUser.workspace.name)
                    LabeledContent("Server", value: ready.server.url.host() ?? ready.server.url.absoluteString)
                }
                Section {
                    Button("Edit Account", systemImage: "pencil") { editsAccount = true }
                        .accessibilityIdentifier("profile-edit")
                }
                if let activity {
                    ProfileActivitySections(model: activity)
                }
            }
            .navigationTitle("My Profile")
            .toolbarTitleDisplayMode(.inline)
            .linkSheet(isPresented: $editsAccount) {
                NavigationStack {
                    AccountView().toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { editsAccount = false }.accessibilityIdentifier("account-done")
                        }
                    }
                }
            }
            .toast(Binding { activity?.toast } set: { activity?.toast = $0 })
            .task {
                guard ready.hasDocmost098Features else { return }
                let model = activity ?? UserProfileModel(userId: user.id, session: session)
                activity = model
                await model.loadListsIfNeeded()
            }
        }
    }
}

/// Workspace members (read-only). On Docmost 0.98 a member opens their profile, as on the web.
struct WorkspaceMembersView: View {
    @Environment(AppSession.self) private var session
    @State private var members = RemoteValue<[WorkspaceMember]>()
    @State private var query = ""

    var body: some View {
        AsyncContentView(state: members.state, retry: load) { members in
            let shown = filtered(members)
            ThemedList(shown) { member in
                if session.ready?.hasDocmost098Features == true {
                    NavigationLink(value: UserProfileRoute(userId: member.id, name: member.displayName)) {
                        row(member)
                    }
                    .accessibilityIdentifier("member-\(member.id)")
                } else {
                    row(member)
                }
            }
            .overlay {
                if shown.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .searchable(text: $query, prompt: "Search members")
        }
        .navigationTitle("Members")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .task { if members.value == nil { await load() } }
    }

    private func row(_ member: WorkspaceMember) -> some View {
        HStack(spacing: 12) {
            AvatarView(name: member.displayName, avatarUrl: member.avatarUrl, baseURL: session.server?.url)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.displayName)
                if let email = member.email {
                    Text(email).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let role = member.role { RoleBadge(role: role) }
        }
    }

    private func filtered(_ members: [WorkspaceMember]) -> [WorkspaceMember] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return members }
        return members.filter {
            $0.displayName.localizedCaseInsensitiveContains(needle) || ($0.email?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        await members.load {
            try await Paginated.all { cursor in
                try await session.load(Endpoints.Workspace.members(PaginationOptions(limit: 100, cursor: cursor)), of: ready)
            }
        }
    }
}

// MARK: - Role names

/// A workspace role beside a member or on a profile; an unknown one (a newer server's) as it is named.
struct RoleBadge: View {
    let role: String

    var body: some View {
        Text(WorkspaceRole(rawValue: role).map { String(localized: $0.title) } ?? role.capitalized)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.themeFill, in: Capsule())
    }
}

/// Role names as the web shows them.
extension WorkspaceRole {
    var title: LocalizedStringResource {
        switch self {
        case .owner: "Owner"
        case .admin: "Admin"
        case .member: "Member"
        }
    }
}

extension SpaceRole {
    var title: LocalizedStringResource {
        switch self {
        case .admin: "Full access"
        case .writer: "Can edit"
        case .reader: "Can view"
        }
    }
}
