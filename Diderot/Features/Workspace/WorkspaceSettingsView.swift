import SwiftUI
import DocmostKit

/// The workspace's settings for its admins: icon, name, sharing, what members may do, security and the trash, with
/// the way to the announcements, AI, API keys and the log. Each shows only where the server's license has it. What isn't here
/// (single sign-on, integrations, the license) opens on the web.
struct WorkspaceSettingsView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.openURL) private var openURL
    @State private var name = ""
    @State private var editsName = false
    @State private var toast: String?

    var body: some View {
        if let ready = session.ready {
            let workspace = ready.currentUser.workspace
            ThemedList {
                Section {
                    IconPicker(hasImage: workspace.logo?.isEmpty == false, save: { try await session.changeIcon(.workspaceIcon, to: $0) },
                               report: { toast = $0 }) {
                        WorkspaceLogoView(size: 72)
                    }
                    .frame(maxWidth: .infinity)
                    EditRow(title: "Name", value: workspace.name) {
                        name = workspace.name
                        editsName = true
                    }
                    .accessibilityIdentifier("workspace-name")
                }
                if ready.entitlements.has(WorkspaceSwitch.disablePublicSharing.feature) || ready.entitlements.has(WorkspaceSwitch.disableExport.feature) {
                    Section("Sharing") {
                        WorkspaceSwitchRow("Public Sharing", .disablePublicSharing, turnsOff: true, warning: SwitchRow.Warning(
                            turning: false, title: "Turn off public sharing?", button: "Turn Off",
                            message: "Every public link in the workspace stops working for good. Turning it on again doesn't bring them back."), report: report)
                        WorkspaceSwitchRow("Export Pages and Spaces", .disableExport, turnsOff: true, report: report)
                    }
                }
                Section("Members") {
                    WorkspaceSwitchRow("Members May Create Templates", .allowMemberTemplates, report: report)
                    WorkspaceSwitchRow("Personal Spaces", .allowPersonalSpaces, report: report)
                    if ready.hasDocmost098Features {
                        Picker("Default Language", selection: Binding { workspace.defaultLocale } set: { locale in
                            save { try await session.change(Endpoints.Workspace.update(defaultLocale: locale)) }
                        }) {
                            ForEach(Workspace.locales, id: \.self) { Text(Locale.current.localizedString(forLanguageCode: $0) ?? $0).tag($0) }
                        }
                    }
                }
                if ready.entitlements.has(WorkspaceSwitch.enforceMfa.feature) {
                    Section {
                        WorkspaceSwitchRow("Require Two-Factor Authentication", .enforceMfa, warning: SwitchRow.Warning(
                            turning: true, title: "Require two-factor authentication?", button: "Require",
                            message: "Whoever hasn't set it up has to do so in the web app at their next sign-in."), report: report)
                    } header: {
                        Text("Security")
                    }
                }
                Section {
                    if ready.entitlements.has("retention") { TrashRetentionRow(days: workspace.trashRetentionDays ?? 30, report: report) }
                    if ready.hasDocmost098Features {
                        NavigationLink(value: HomeRoute.deletedSpaces) { Label("Deleted Spaces", systemImage: "trash") }
                    }
                } footer: {
                    if ready.entitlements.has("retention") { Text("Deleted pages and spaces go for good after this time.") }
                }
                Section {
                    if ready.entitlements.has("announcements") {
                        NavigationLink(value: HomeRoute.announcements) { Label("Announcements", systemImage: "megaphone") }
                            .accessibilityIdentifier("workspace-announcements")
                    }
                    if ready.entitlements.has(WorkspaceSwitch.aiSearch.feature) || ready.entitlements.has(WorkspaceSwitch.mcpEnabled.feature) {
                        NavigationLink(value: HomeRoute.ai) { Label("Artificial Intelligence", systemImage: "sparkles") }
                            .accessibilityIdentifier("workspace-ai")
                    }
                    if ready.entitlements.has(WorkspaceSwitch.restrictApiToAdmins.feature) {
                        NavigationLink(value: HomeRoute.apiKeys(ofEveryone: true)) { Label("API Keys", systemImage: "key") }
                            .accessibilityIdentifier("workspace-api-keys")
                    }
                    if ready.entitlements.has("audit:logs"), ready.currentUser.user.workspaceRole == .owner {
                        NavigationLink(value: HomeRoute.auditLog) { Label("Activity Log", systemImage: "list.bullet.clipboard") }
                            .accessibilityIdentifier("workspace-audit")
                    }
                }
                Section {
                    Button("More Settings on the Web", systemImage: "safari") {
                        openURL(ready.server.url.appending(path: "settings/workspace"))
                    }
                }
            }
            .navigationTitle("Workspace Settings")
            .toolbarTitleDisplayMode(.inline)
            .alert("Name", isPresented: $editsName) {
                TextField("Name", text: $name)
                Button("Save") { save { try await session.change(Endpoints.Workspace.update(name: name)) } }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .toast($toast)
        }
    }

    private func report(_ message: String) { toast = message }

    private func save(_ change: @escaping () async throws -> Void) {
        Task {
            do { try await change() } catch { toast = error.userMessage }
        }
    }
}

/// One of the workspace's switches, where the server's license has it.
struct WorkspaceSwitchRow: View {
    let title: LocalizedStringKey
    let setting: WorkspaceSwitch
    /// The server keeps whether it is forbidden, the switch shows whether it is allowed.
    var turnsOff = false
    var warning: SwitchRow.Warning?
    let report: (String) -> Void
    @Environment(AppSession.self) private var session

    init(_ title: LocalizedStringKey, _ setting: WorkspaceSwitch, turnsOff: Bool = false, warning: SwitchRow.Warning? = nil,
         report: @escaping (String) -> Void) {
        self.title = title
        self.setting = setting
        self.turnsOff = turnsOff
        self.warning = warning
        self.report = report
    }

    var body: some View {
        if let ready = session.ready, ready.entitlements.has(setting.feature) {
            SwitchRow(title: title, isOn: ready.currentUser.workspace.isOn(setting) != turnsOff, warning: warning, report: report) {
                try await session.change(Endpoints.Workspace.update(setting, isOn: $0 != turnsOff))
            }
            .accessibilityIdentifier("workspace-\(setting.rawValue)")
        }
    }
}

/// How long the trash keeps what was deleted. A shorter time is asked about first: it deletes what is older than that.
private struct TrashRetentionRow: View {
    let days: Int
    let report: (String) -> Void
    @Environment(AppSession.self) private var session
    @State private var shorter: Int?

    var body: some View {
        Picker("Empty Trash After", selection: Binding { days } set: { new in
            if new < days { shorter = new } else { save(new) }
        }) {
            // With the one set on the web, which takes any number of days.
            ForEach(Set([7, 14, 30, 60, 90, 180, 365, days]).sorted(), id: \.self) { Text(Self.title($0)).tag($0) }
        }
        .accessibilityIdentifier("workspace-trash-retention")
        .confirmationDialog("Empty the trash sooner?", isPresented: Binding { shorter != nil } set: { if !$0 { shorter = nil } },
                            titleVisibility: .visible, presenting: shorter) { days in
            Button("Change", role: .destructive) { save(days) }
        } message: { days in
            Text("What has been in the trash for longer than \(Self.title(days)) is deleted for good.")
        }
    }

    private static func title(_ days: Int) -> String {
        Duration.seconds(days * 86_400).formatted(.units(allowed: [.days], width: .wide))
    }

    private func save(_ days: Int) {
        Task {
            do { try await session.change(Endpoints.Workspace.update(trashRetentionDays: days)) } catch { report(error.userMessage) }
        }
    }
}

/// What the workspace's AI may do, and the server's MCP address for AI assistants.
struct AISettingsView: View {
    @Environment(AppSession.self) private var session
    @State private var toast: String?

    var body: some View {
        if let ready = session.ready {
            let workspace = ready.currentUser.workspace
            ThemedList {
                if ready.entitlements.has(WorkspaceSwitch.aiSearch.feature) {
                    Section {
                        WorkspaceSwitchRow("Answers in the Search", .aiSearch, report: report)
                        WorkspaceSwitchRow("Writing Help in the Editor", .generativeAi, report: report)
                    }
                    Section {
                        WorkspaceSwitchRow("AI Chat", .aiChat, report: report)
                        if workspace.isOn(.aiChat) {
                            WorkspaceSwitchRow("Read Only", .aiChatReadOnly, report: report)
                            WorkspaceSwitchRow("Workspace Content Only", .aiChatWorkspaceKnowledgeOnly, report: report)
                        }
                    } footer: {
                        if workspace.isOn(.aiChat), ready.entitlements.has(WorkspaceSwitch.aiChatReadOnly.feature) {
                            Text("Read only, it searches and reads pages but doesn't create or change any. With workspace content only, it answers from your pages alone.")
                        }
                    }
                }
                if ready.entitlements.has(WorkspaceSwitch.mcpEnabled.feature) {
                    Section {
                        WorkspaceSwitchRow("MCP Server", .mcpEnabled, report: report)
                        if workspace.isOn(.mcpEnabled) {
                            let address = ready.server.url.appending(path: "mcp")
                            Button {
                                UIPasteboard.general.url = address
                                toast = String(localized: "Link copied")
                            } label: {
                                Label { Text(address.absoluteString).font(.footnote.monospaced()) } icon: { Image(systemName: "doc.on.doc") }
                            }
                            .accessibilityLabel("Copy Link")
                            .accessibilityValue(address.absoluteString)
                            WorkspaceSwitchRow("Sign-In with Docmost Only", .enforceMcpOauth, report: report)
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Through it, AI assistants read and change pages as the person who connects them.")
                            if workspace.isOn(.mcpEnabled), ready.entitlements.has(WorkspaceSwitch.enforceMcpOauth.feature) {
                                Text("With sign-in only, API keys don't work there.")
                            }
                        }
                    }
                }
            }
            .navigationTitle("Artificial Intelligence")
            .toolbarTitleDisplayMode(.inline)
            .toast($toast)
        }
    }

    private func report(_ message: String) { toast = message }
}
