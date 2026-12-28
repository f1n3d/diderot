import SwiftUI
import DocmostKit

/// Sign-in: password and LDAP natively, SSO in the embedded browser, MFA as a second step.
struct LoginView: View {
    @Environment(AppSession.self) private var session
    let server: ServerInfo

    @State private var email = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var browserLoginURL: URL?
    @State private var mfaChallenge: MFAChallenge?
    @State private var ldapProvider: AuthProvider?
    @State private var hasSavedContent = false
    @State private var isRetrying = false
    @FocusState private var focusedField: Field?

    private enum Field { case email, password }

    private var isAuthenticating: Bool {
        if case .authenticating = session.state { return true }
        return false
    }

    private var canSubmit: Bool {
        !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty && !isAuthenticating
    }

    /// The start couldn't check this server's saved sign-in (`AppSession.uncheckedSignIn`).
    private var hasUncheckedSignIn: Bool {
        session.uncheckedSignIn.map { ServerKey($0.serverURL) == ServerKey(server.url) } == true
    }

    private var providers: [AuthProvider] { server.workspace?.providers ?? [] }
    private var requiresSso: Bool { server.workspace?.requiresSso == true }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    WorkspaceHeader(server: server)
                } footer: {
                    if server.url.scheme == "http" {
                        Label("Unencrypted connection: your password and your session travel unprotected.", systemImage: "lock.open")
                            .foregroundStyle(.orange)
                            .accessibilityIdentifier("login-unencrypted")
                    }
                }

                if hasUncheckedSignIn {
                    Section {
                        Button {
                            Task {
                                isRetrying = true
                                await session.retryUncheckedSignIn()
                                isRetrying = false
                            }
                        } label: {
                            HStack {
                                Text("Try Again")
                                if isRetrying { Spacer(); ProgressView() }
                            }
                        }
                        .disabled(isRetrying || isAuthenticating)
                        .accessibilityIdentifier("login-retry-saved")
                    } header: {
                        Text("Can't reach the server")
                    } footer: {
                        Text("Your sign-in is still saved, but the server didn't answer to confirm it. The app tries again when the network changes or when you come back to it.")
                    }
                }

                if !requiresSso {
                    passwordSection
                }

                if !providers.isEmpty {
                    Section("Single sign-on") {
                        ForEach(providers) { provider in
                            Button {
                                if provider.isLDAP {
                                    ldapProvider = provider
                                } else {
                                    browserLoginURL = Endpoints.SSO.browserLoginURL(server: server.url, provider: provider, workspaceId: server.workspace?.id)
                                }
                            } label: {
                                Label("Continue with \(provider.name)", systemImage: provider.isLDAP ? "person.text.rectangle" : "building.2")
                            }
                        }
                    }
                }

                Section {
                    Button {
                        browserLoginURL = server.url.appending(path: "login")
                    } label: {
                        Label("Sign in in Browser", systemImage: "safari")
                    }
                } footer: {
                    Text(requiresSso
                         ? "This workspace requires single sign-on. The browser sign-in handles it, including two-factor authentication."
                         : "Use the browser sign-in if your account uses single sign-on or two-factor authentication.")
                }

                if hasSavedContent {
                    Section {
                        Button("Clear Saved Content", role: .destructive) {
                            Task {
                                await session.clearSavedContent(of: server)
                                hasSavedContent = await session.hasSavedContent(of: server)
                            }
                        }
                        .disabled(isAuthenticating)
                    } footer: {
                        Text("Pages and images from your last sign-in stay here for reading offline once you sign in again.")
                    }
                }
            }
            .navigationTitle("Sign In")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Change Server") { session.beginAddingServer() }
                        .disabled(isAuthenticating)
                }
            }
            .onAppear {
                #if DEBUG
                if DebugLaunch.browserLogin {
                    browserLoginURL = server.url.appending(path: "login")
                    return
                }
                #endif
                if !requiresSso {
                    focusedField = .email
                }
            }
            // A restored sign-in has no workspace info (SSO, providers, logo) yet; retries after a failed sign-in.
            .task(id: isAuthenticating) { await session.loadWorkspaceInfo() }
            .task(id: server.url) { hasSavedContent = await session.hasSavedContent(of: server) }
            .linkSheet(item: $browserLoginURL) { url in
                BrowserLoginView(server: server, startURL: url)
            }
            .linkSheet(item: $mfaChallenge) { challenge in
                MFACodeView(challenge: challenge, server: server)
            }
            .linkSheet(item: $ldapProvider) { provider in
                LDAPLoginView(provider: provider, server: server)
            }
        }
    }

    @ViewBuilder
    private var passwordSection: some View {
        Section("Sign in") {
            TextField("Email", text: $email)
                .accessibilityIdentifier("login-email")
                .keyboardType(.emailAddress)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .email)
                .submitLabel(.next)
                .onSubmit { focusedField = .password }
            SecureField("Password", text: $password)
                .accessibilityIdentifier("login-password")
                .textContentType(.password)
                .focused($focusedField, equals: .password)
                .submitLabel(.go)
                .onSubmit(submit)
        }

        FormErrorSection(message: errorMessage)

        Section {
            Button(action: submit) {
                BusyLabel(title: "Sign In", isBusy: isAuthenticating)
            }
            .disabled(!canSubmit)
            .accessibilityIdentifier("login-submit")
        }
    }

    private func submit() {
        guard canSubmit else { return }
        errorMessage = nil
        Task {
            do {
                let outcome = try await session.signIn(email: email.trimmingCharacters(in: .whitespaces), password: password, at: server)
                if case .mfaRequired(let challenge) = outcome {
                    if challenge.needsSetup {
                        errorMessage = AppSessionError.mfaSetupRequired.localizedDescription
                    } else {
                        mfaChallenge = challenge
                    }
                }
            } catch is CancellationError {
                // The app shows another server now: this screen is closing.
            } catch {
                errorMessage = error.userMessage
                password = ""
                focusedField = .password
            }
        }
    }
}

extension MFAChallenge: @retroactive Identifiable {
    public var id: String { mfaToken ?? "mfa" }
}

/// Second sign-in step: a 6-digit authenticator code or an 8-digit backup code.
struct MFACodeView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let challenge: MFAChallenge
    let server: ServerInfo
    @State private var code = ""
    @State private var errorMessage: String?
    @State private var isVerifying = false
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("Code", text: $code)
                        // Backup codes have letters too, all capitals.
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .textContentType(.oneTimeCode)
                        .focused($isFocused)
                        .onSubmit(verify)
                } header: {
                    Text("Two-factor authentication")
                } footer: {
                    Text("Enter the 6-digit code from your authenticator app or one of your backup codes. The code must be entered within five minutes.")
                }
                FormErrorSection(message: errorMessage)
                Section {
                    Button(action: verify) {
                        BusyLabel(title: "Verify", isBusy: isVerifying)
                    }
                    .disabled(code.trimmingCharacters(in: .whitespaces).count < 6 || isVerifying)
                }
            }
            .navigationTitle("Verify")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear { isFocused = true }
        }
        .interactiveDismissDisabled(isVerifying)
        // A saved sign-in the start couldn't check waits while the code is asked for (`AppSession.endMFA`).
        .onDisappear { session.endMFA(at: server) }
    }

    private func verify() {
        guard !isVerifying else { return }
        isVerifying = true
        errorMessage = nil
        Task {
            defer { isVerifying = false }
            do {
                try await session.completeMFA(challenge, code: code, at: server)
                dismiss()
            } catch is CancellationError {
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}

/// LDAP sign-in with username and password (Enterprise).
struct LDAPLoginView: View {
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    let provider: AuthProvider
    let server: ServerInfo
    @State private var username = ""
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var mfaChallenge: MFAChallenge?

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section(provider.name) {
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .onSubmit(submit)
                }
                FormErrorSection(message: errorMessage)
                Section {
                    Button(action: submit) {
                        BusyLabel(title: "Sign In", isBusy: isSubmitting)
                    }
                    .disabled(username.isEmpty || password.isEmpty || isSubmitting)
                }
            }
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // Not while it signs in: an answer that asks for an MFA code needs this sheet to show the code sheet.
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(isSubmitting) }
            }
            .linkSheet(item: $mfaChallenge) { challenge in
                MFACodeView(challenge: challenge, server: server)
            }
        }
        .interactiveDismissDisabled(isSubmitting)
    }

    private func submit() {
        guard !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        Task {
            defer { isSubmitting = false }
            do {
                let outcome = try await session.signInWithLDAP(providerId: provider.id, username: username, password: password, at: server)
                switch outcome {
                case .signedIn: dismiss()
                case .mfaRequired(let challenge):
                    if challenge.needsSetup {
                        errorMessage = AppSessionError.mfaSetupRequired.localizedDescription
                    } else {
                        mfaChallenge = challenge
                    }
                }
            } catch is CancellationError {
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}

/// Workspace name and logo, with the server address below.
struct WorkspaceHeader: View {
    let server: ServerInfo

    var body: some View {
        HStack(spacing: 12) {
            RemoteThumbnail(url: ImageURL.resolve(server.workspace?.logo, kind: .workspaceIcon, baseURL: server.url), server: server.url,
                            size: 44, shape: RoundedRectangle(cornerRadius: 10)) { placeholder }
            VStack(alignment: .leading) {
                Text(server.displayName)
                    .font(.headline)
                Text(server.url.host() ?? server.url.absoluteString)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var placeholder: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(.tint.opacity(0.15))
            .frame(width: 44, height: 44)
            .overlay {
                Text(String(server.displayName.prefix(1)).uppercased())
                    .font(.title3.bold())
                    .foregroundStyle(.tint)
            }
    }
}
