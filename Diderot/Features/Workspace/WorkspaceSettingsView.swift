import SwiftUI
import DocmostKit

/// The workspace's settings for its admins: icon, name, sharing and what members may do. Each switch shows only where the
/// server's license has it. What isn't here opens on the web.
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
                        row("Public Sharing", .disablePublicSharing, turnsOff: true, warning: SwitchRow.Warning(
                            turning: false, title: "Turn off public sharing?", button: "Turn Off",
                            message: "Every public link in the workspace stops working for good. Turning it on again doesn't bring them back."))
                        row("Export Pages and Spaces", .disableExport, turnsOff: true)
                    }
                }
                Section("Members") {
                    row("Members May Create Templates", .allowMemberTemplates)
                    row("Personal Spaces", .allowPersonalSpaces)
                    if ready.hasDocmost098Features {
                        Picker("Default Language", selection: Binding { workspace.defaultLocale } set: { locale in
                            save { try await session.change(Endpoints.Workspace.update(defaultLocale: locale)) }
                        }) {
                            ForEach(Workspace.locales, id: \.self) { Text(Locale.current.localizedString(forLanguageCode: $0) ?? $0).tag($0) }
                        }
                    }
                }
                if ready.hasDocmost098Features {
                    Section {
                        NavigationLink(value: HomeRoute.deletedSpaces) { Label("Deleted Spaces", systemImage: "trash") }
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

    /// `turnsOff`: the server keeps whether it is forbidden, the switch shows whether it is allowed.
    @ViewBuilder
    private func row(_ title: LocalizedStringKey, _ setting: WorkspaceSwitch, turnsOff: Bool = false, warning: SwitchRow.Warning? = nil) -> some View {
        if let ready = session.ready, ready.entitlements.has(setting.feature) {
            SwitchRow(title: title, isOn: ready.currentUser.workspace.isOn(setting) != turnsOff, warning: warning, report: { toast = $0 }) {
                try await session.change(Endpoints.Workspace.update(setting, isOn: $0 != turnsOff))
            }
            .accessibilityIdentifier("workspace-\(setting.rawValue)")
        }
    }

    private func save(_ change: @escaping () async throws -> Void) {
        Task {
            do { try await change() } catch { toast = error.userMessage }
        }
    }
}
