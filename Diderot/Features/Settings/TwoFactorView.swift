import CoreImage
import SwiftUI
import DocmostKit

/// The person's second sign-in step (license feature `mfa`): a code from an authenticator app, and backup codes for when
/// that is out of reach.
struct TwoFactorView: View {
    /// Whether the server wants the password to turn it off or make new codes: not from someone who only has SSO.
    let needsPassword: Bool
    @Environment(AppSession.self) private var session
    @State private var status = RemoteValue<Endpoints.MFA.Status>()
    @State private var sheet: Sheet?
    @State private var toast: String?

    private enum Sheet: Identifiable {
        case setup, newCodes, turnOff
        var id: Self { self }
    }

    var body: some View {
        AsyncContentView(state: status.state, retry: load) { status in
            ThemedList {
                if status.isEnabled {
                    Section {
                        LabeledContent("Two-Factor Authentication") { Text("On") }
                        LabeledContent("Backup codes left", value: "\(status.backupCodesCount ?? 0)")
                    }
                    Section {
                        Button("New Backup Codes…") { sheet = .newCodes }
                        Button("Turn Off…", role: .destructive) { sheet = .turnOff }
                            .accessibilityIdentifier("mfa-turn-off")
                    }
                } else {
                    Section {
                        Button("Set Up…") { sheet = .setup }
                            .accessibilityIdentifier("mfa-set-up")
                    } footer: {
                        Text("When you sign in with your password, Docmost then also asks for a code from an authenticator app, such as Apple's Passwords.")
                    }
                }
            }
        }
        .navigationTitle("Two-Factor Authentication")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .linkSheet(item: $sheet, onDismiss: { Task { await load() } }) { sheet in
            switch sheet {
            case .setup: TwoFactorSetupSheet()
            case .newCodes: NewBackupCodesSheet(needsPassword: needsPassword)
            case .turnOff: TurnOffTwoFactorSheet(needsPassword: needsPassword)
            }
        }
        .toast($toast)
        .task { await load() }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        if let failed = await status.load(fetch: { try await session.load(Endpoints.MFA.status, of: ready) }) {
            toast = failed.userMessage
        }
    }
}

/// The key for the authenticator app, then a code from it, then the backup codes.
private struct TwoFactorSetupSheet: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var setup = RemoteValue<Endpoints.MFA.Setup>()
    @State private var code = ""
    @State private var codes: [String]?
    @State private var isSending = false
    @State private var errorMessage: String?

    var body: some View {
        if let codes {
            BackupCodesView(codes: codes)
        } else {
            NavigationStack {
                AsyncContentView(state: setup.state, retry: load) { setup in
                    ThemedForm {
                        Section {
                            keyRows(setup)
                        } header: {
                            Text("1. Add the key")
                        } footer: {
                            Text("Open it in the authenticator app on this device, or scan the code with another one.")
                        }
                        Section {
                            TextField("Code", text: $code)
                                .keyboardType(.numberPad)
                                .textContentType(.oneTimeCode)
                                .accessibilityIdentifier("mfa-code")
                        } header: {
                            Text("2. Enter the app's code")
                        }
                        FormErrorSection(message: errorMessage)
                    }
                }
                .navigationTitle("Two-Factor")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSending) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: turnOn) { BusyLabel(title: "Turn On", isBusy: isSending) }
                            .disabled(code.trimmingCharacters(in: .whitespaces).count < 6 || isSending)
                            .accessibilityIdentifier("mfa-turn-on")
                    }
                }
            }
            // Closed while the server turns it on, the backup codes would never show.
            .interactiveDismissDisabled(isSending)
            .task { if setup.value == nil { await load() } }
        }
    }

    @ViewBuilder
    private func keyRows(_ setup: Endpoints.MFA.Setup) -> some View {
        if let data = setup.qrImage {
            if let url = OTPAuthLink.url(inQRCode: data) {
                Button("Open in Authenticator App", systemImage: "key") { open(url) }
            }
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .frame(maxWidth: 200)
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel("QR code for the authenticator app")
                    .modifier(HiddenWhileInactive())
            }
        }
        Button {
            Pasteboard.copySecret(setup.manualKey)
        } label: {
            Label { Text(setup.manualKey).font(.footnote.monospaced()) } icon: { Image(systemName: "doc.on.doc") }
        }
        .accessibilityLabel("Copy Key")
        .accessibilityValue(setup.manualKey)
        .accessibilityIdentifier("mfa-key")
        .modifier(HiddenWhileInactive())
    }

    /// Straight to the system: the key in the link is the person's own, just made for them.
    private func open(_ url: URL) {
        Task {
            if await !UIApplication.shared.open(url) { errorMessage = String(localized: "No app can open this link.") }
        }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        await setup.load { try await session.load(Endpoints.MFA.setup, of: ready) }
    }

    private func turnOn() {
        guard let ready = session.ready else { return }
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                codes = try await session.send(Endpoints.MFA.enable(code: code.trimmingCharacters(in: .whitespaces)), on: ready).backupCodes
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}

private struct NewBackupCodesSheet: View {
    let needsPassword: Bool
    @Environment(AppSession.self) private var session
    @State private var password = ""
    @State private var codes: [String]?

    var body: some View {
        if let codes {
            BackupCodesView(codes: codes)
        } else {
            ChangeSheet(title: "New Backup Codes", save: "Create", isComplete: !needsPassword || !password.isEmpty, closes: false) {
                guard let ready = session.ready else { throw SwitchedServer() }
                codes = try await session.send(Endpoints.MFA.generateBackupCodes(password: needsPassword ? password : nil), on: ready).backupCodes
            } fields: {
                Section {
                    if needsPassword { SecureField("Current Password", text: $password).textContentType(.password) }
                } footer: {
                    Text("Your old backup codes stop working.")
                }
            }
        }
    }
}

private struct TurnOffTwoFactorSheet: View {
    let needsPassword: Bool
    @Environment(AppSession.self) private var session
    @State private var password = ""

    var body: some View {
        ChangeSheet(title: "Two-Factor", save: "Turn Off", isComplete: !needsPassword || !password.isEmpty) {
            guard let ready = session.ready else { throw SwitchedServer() }
            _ = try await session.send(Endpoints.MFA.disable(password: needsPassword ? password : nil), on: ready)
        } fields: {
            Section {
                if needsPassword { SecureField("Current Password", text: $password).textContentType(.password) }
            } footer: {
                Text("Your password alone is then enough to sign in.")
            }
        }
    }
}

/// The backup codes, which the server names only once.
private struct BackupCodesView: View {
    let codes: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    // Not selectable: the system's "Copy" would pass `Pasteboard.copySecret` by.
                    ForEach(codes, id: \.self) { Text($0).font(.body.monospaced()).modifier(HiddenWhileInactive()) }
                } footer: {
                    Text("Keep these codes in a safe place: each signs you in once when you don't have your authenticator app. They aren't shown again.")
                }
                Section {
                    Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copySecret(codes.joined(separator: "\n")) }
                    ShareLink(item: codes.joined(separator: "\n")) { Label("Share…", systemImage: "square.and.arrow.up") }
                }
            }
            .navigationTitle("Backup Codes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("mfa-codes-done")
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

enum Pasteboard {
    /// On this device only, for ten minutes: a key or code left there would reach every app and the person's other devices.
    static func copySecret(_ text: String) {
        UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: text]],
                                      options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(600)])
    }
}

nonisolated enum OTPAuthLink {
    /// What the QR code says, for the authenticator app on the device that shows it, which can't scan its own screen;
    /// nil unless it is such a link: the app opens it without asking.
    static func url(inQRCode image: Data) -> URL? {
        guard let image = CIImage(data: image),
              let code = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: image).first as? CIQRCodeFeature,
              let url = code.messageString.flatMap(URL.init(string:)), url.scheme?.lowercased() == "otpauth"
        else { return nil }
        return url
    }
}
