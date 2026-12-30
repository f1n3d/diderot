import StoreKit
import SwiftUI
import DocmostKit

/// Account, workspace, session and debug tools.
struct SettingsView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @AppStorage(RenderContext.loadsOtherServersKey) private var loadsOtherServers = false
    @State private var logFile: URL?
    @State private var logError: String?

    var body: some View {
        NavigationStack {
            if let ready = session.ready {
                ThemedList {
                    Section("Account") {
                        LabeledContent("Name", value: ready.currentUser.user.displayName)
                        LabeledContent("Email", value: ready.currentUser.user.email)
                        LabeledContent("Role", value: String(localized: ready.currentUser.user.workspaceRole.title))
                        NavigationLink { AccountView() } label: { Label("Edit Account", systemImage: "pencil") }
                            .accessibilityIdentifier("settings-account")
                    }
                    Section {
                        LabeledContent("Name", value: ready.currentUser.workspace.name)
                        LabeledContent("Members", value: "\(ready.currentUser.workspace.memberCount ?? 0)")
                        LabeledContent("Edition", value: ready.entitlements.tier.capitalized)
                        LabeledContent("Server", value: ready.server.url.absoluteString)
                        // Docmost Cloud names none.
                        if let version = ready.serverVersion {
                            LabeledContent("Docmost Version", value: version)
                        }
                    } header: {
                        Text("Workspace")
                    } footer: {
                        Text("This version of the app supports Docmost \(ReadySession.oldestSupportedVersion) to \(ReadySession.newestSupportedVersion). On servers with a newer version, pages are read-only in the app to protect your content. You can still edit them in the web editor.")
                            .accessibilityIdentifier("settings-supported-versions")
                    }
                    Section("Session") {
                        if let expiresAt = ready.tokenClaims?.expiresAt {
                            LabeledContent("Signed in until") {
                                Text(expiresAt, format: .dateTime.day().month().year())
                            }
                        }
                        if session.tokenExpiresSoon {
                            Label("Your session expires soon. You will need to sign in again.", systemImage: "clock.badge.exclamationmark")
                                .foregroundStyle(.orange)
                        }
                        NavigationLink {
                            SessionsView()
                        } label: {
                            Label("Devices", systemImage: "laptopcomputer.and.iphone")
                        }
                        NavigationLink {
                            ServersView()
                        } label: {
                            Label("Servers", systemImage: "server.rack")
                        }
                        .accessibilityIdentifier("settings-servers")
                        Button("Sign Out", role: .destructive) {
                            Task {
                                await session.signOut()
                                dismiss()
                            }
                        }
                    }
                    Section("App Icon") {
                        AppIconPicker()
                    }
                    Section {
                        Toggle("Load Content from Other Servers", isOn: $loadsOtherServers)
                    } header: {
                        Text("Privacy")
                    } footer: {
                        Text("Pages can show images, videos and PDFs from other websites. Off, they load only when you tap them: loading tells that website who reads the page and when.")
                    }
                    Section("Offline") {
                        LabeledContent("Saved content", value: cacheSizeText)
                        Button("Clear Saved Content", role: .destructive) {
                            Task {
                                await session.clearCache()
                                await updateCacheSize()
                            }
                        }
                    }
                    Section("Diagnostics") {
                        Button("Export Logs", systemImage: "square.and.arrow.up") {
                            Task {
                                do {
                                    logFile = try await LogExporter.export()
                                } catch {
                                    logError = error.userMessage
                                }
                            }
                        }
                        if let logError {
                            Text(logError).font(.footnote).foregroundStyle(.red)
                        }
                        LabeledContent("Version", value: Self.versionString)
                    }
                    Section("About") {
                        // Not where purchases are blocked, as on many managed devices.
                        if AppStore.canMakePayments {
                            NavigationLink {
                                TipsView()
                            } label: {
                                Label("Support Diderot", systemImage: "heart")
                            }
                            .accessibilityIdentifier("settings-tips")
                        }
                        NavigationLink {
                            LicensesView()
                        } label: {
                            Label("Licenses", systemImage: "doc.plaintext")
                        }
                        .accessibilityIdentifier("settings-licenses")
                    }
                }
                .navigationTitle("Settings")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                            .accessibilityIdentifier("settings-done")
                    }
                }
                .linkSheet(item: $logFile) { url in
                    ShareSheet(items: [url])
                }
                .task { await updateCacheSize() }
            }
        }
    }

    @State private var cacheSizeText = "–"

    private func updateCacheSize() async {
        guard let ready = session.ready else { return }
        let bytes = await ready.cache.totalSize()
        cacheSizeText = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private static var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build)) · Kit \(DocmostKitInfo.version)"
    }
}

extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

/// UIKit share sheet: `ShareLink` can't share temporary files created from a button action.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
