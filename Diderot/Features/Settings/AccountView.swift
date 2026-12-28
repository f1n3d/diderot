import SwiftUI
import DocmostKit

/// The person's own account: picture, name, email, password, second sign-in step and which emails Docmost sends. The
/// web's other preferences (page width, toolbar, language) only act there.
struct AccountView: View {
    @Environment(AppSession.self) private var session
    @State private var name = ""
    @State private var editsName = false
    @State private var sheet: AccountSheet?
    /// The switch on its way to the server: it would jump back until that has answered. The others wait, as each answer
    /// holds all of them and an older one could come last.
    @State private var pending: (notification: EmailNotification, isOn: Bool)?
    @State private var toast: String?

    var body: some View {
        if let ready = session.ready {
            let user = ready.currentUser.user
            ThemedList {
                Section {
                    IconPicker(hasImage: user.avatarUrl?.isEmpty == false, save: { try await session.changeIcon(.avatar, to: $0) },
                               report: { toast = $0 }) {
                        AvatarView(name: user.displayName, avatarUrl: user.avatarUrl, baseURL: ready.server.url, size: 88)
                    }
                    .frame(maxWidth: .infinity)
                }
                Section {
                    row("Name", value: user.displayName, id: "account-name") {
                        name = user.name ?? ""
                        editsName = true
                    }
                    // Someone who signs in through SSO has no password to confirm the change with.
                    if user.hasGeneratedPassword == true || ready.currentUser.workspace.enforceSso == true {
                        LabeledContent("Email", value: user.email)
                    } else {
                        row("Email", value: user.email, id: "account-email") { sheet = .email }
                        Button("Change Password…") { sheet = .password }
                            .accessibilityIdentifier("account-password")
                    }
                    if ready.entitlements.has("mfa") {
                        NavigationLink("Two-Factor Authentication") { TwoFactorView(needsPassword: user.hasGeneratedPassword != true) }
                            .accessibilityIdentifier("account-mfa")
                    }
                }
                Section {
                    ForEach(EmailNotification.allCases, id: \.self) { notification in
                        Toggle(notification.title, isOn: Binding {
                            pending?.notification == notification ? pending?.isOn == true : user.receives(notification)
                        } set: { set(notification, $0) })
                        .disabled(pending != nil)
                        .accessibilityIdentifier("email-\(notification.rawValue)")
                    }
                } header: {
                    Text("Emails")
                } footer: {
                    Text("Docmost sends these emails if its administrator has set up a mail server.")
                }
            }
            .navigationTitle("Account")
            .toolbarTitleDisplayMode(.inline)
            .alert("Name", isPresented: $editsName) {
                TextField("Name", text: $name)
                    .textContentType(.name)
                Button("Save") { save { try await session.change(Endpoints.Users.update(name: name)) } }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel", role: .cancel) {}
            }
            .linkSheet(item: $sheet) { sheet in
                switch sheet {
                case .email: ChangeEmailSheet(email: user.email)
                case .password: ChangePasswordSheet { toast = String(localized: "Password changed") }
                }
            }
            .toast($toast)
        }
    }

    private func row(_ title: LocalizedStringKey, value: String, id: String, edit: @escaping () -> Void) -> some View {
        Button(action: edit) {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(value)
                    Image(systemName: "pencil").font(.footnote).accessibilityHidden(true)
                }
            } label: {
                Text(title).foregroundStyle(Color.primary)
            }
        }
        .accessibilityIdentifier(id)
    }

    private func set(_ notification: EmailNotification, _ isOn: Bool) {
        pending = (notification, isOn)
        save {
            defer { pending = nil }
            try await session.change(Endpoints.Users.update(notification, isOn: isOn))
        }
    }

    private func save(_ change: @escaping () async throws -> Void) {
        Task {
            do { try await change() } catch { toast = error.userMessage }
        }
    }
}

private enum AccountSheet: Identifiable {
    case email, password
    var id: Self { self }
}

extension EmailNotification {
    var title: LocalizedStringKey {
        switch self {
        case .pageUpdated: "Changes to pages you watch"
        case .pageMention: "Mentions on pages"
        case .commentMention: "Mentions in comments"
        case .commentCreated: "Replies in your comment threads"
        case .commentResolved: "Your comments being resolved"
        }
    }
}

/// A form that sends one change and closes once the server has taken it, else says why not.
struct ChangeSheet<Fields: View>: View {
    let title: LocalizedStringKey
    var save: LocalizedStringKey = "Save"
    /// Whether the fields hold something to send.
    let isComplete: Bool
    /// False where the sheet goes on to show what came back.
    var closes = true
    let send: () async throws -> Void
    @ViewBuilder let fields: Fields
    @Environment(\.dismiss) private var dismiss
    @State private var isSending = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ThemedForm {
                fields
                FormErrorSection(message: errorMessage)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: submit) { BusyLabel(title: save, isBusy: isSending) }
                        .disabled(!isComplete || isSending)
                        .accessibilityIdentifier("change-save")
                }
            }
        }
        .interactiveDismissDisabled(isSending)
    }

    private func submit() {
        isSending = true
        errorMessage = nil
        Task {
            defer { isSending = false }
            do {
                try await send()
                if closes { dismiss() }
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}

private struct ChangeEmailSheet: View {
    @Environment(AppSession.self) private var session
    @State var email: String
    @State private var password = ""

    var body: some View {
        ChangeSheet(title: "Email", isComplete: email.contains("@") && !password.isEmpty) {
            try await session.change(Endpoints.Users.update(email: email.trimmingCharacters(in: .whitespaces), password: password))
        } fields: {
            Section {
                TextField("Email", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("Current Password", text: $password)
                    .textContentType(.password)
            } footer: {
                Text("You sign in with this address from then on.")
            }
        }
    }
}

private struct ChangePasswordSheet: View {
    let changed: () -> Void
    @Environment(AppSession.self) private var session
    @State private var old = ""
    @State private var new = ""
    @State private var repeated = ""

    var body: some View {
        ChangeSheet(title: "Password", isComplete: !old.isEmpty && new.count >= 8 && new == repeated) {
            guard let ready = session.ready else { throw SwitchedServer() }
            _ = try await session.send(Endpoints.Auth.changePassword(from: old, to: new), on: ready)
            changed()
        } fields: {
            Section {
                SecureField("Current Password", text: $old)
                    .textContentType(.password)
            }
            Section {
                SecureField("New Password", text: $new)
                    .textContentType(.newPassword)
                SecureField("Repeat New Password", text: $repeated)
                    .textContentType(.newPassword)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("At least 8 characters. Your other devices are signed out.")
                    if !repeated.isEmpty, new != repeated {
                        Text("The new passwords don't match.").foregroundStyle(.red)
                    }
                }
            }
        }
    }
}
