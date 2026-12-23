import SwiftUI
import DocmostKit

/// First step: enter and verify the server address.
struct ServerSetupView: View {
    @Environment(AppSession.self) private var session
    @State private var address = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?
    @State private var warnsUnencrypted = false
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("wiki.example.com", text: $address)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .submitLabel(.go)
                        .onSubmit { connect() }
                        .accessibilityIdentifier("server-address")
                } header: {
                    Text("Server")
                } footer: {
                    Text("The address of your Docmost instance, for example https://wiki.example.com.")
                }

                FormErrorSection(message: errorMessage)

                Section {
                    Button(action: connect) {
                        BusyLabel(title: "Continue", isBusy: isConnecting)
                    }
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isConnecting)
                    .accessibilityIdentifier("server-continue")
                }

                // The way out of the sign-in screen of a saved server that doesn't answer leads here (Change Server), and
                // the server list shows only once signed in: Cancel restores that server again, and typing another
                // server's address signs in there anew, ending its saved sign-in. Each of these opens with its own.
                if session.hasAccounts {
                    Section("Saved Servers") {
                        ForEach(session.accounts) { account in
                            Button {
                                Task { await session.switchTo(account) }
                            } label: {
                                SavedServerLabel(account: account)
                            }
                            // A switch meanwhile would be undone by the address check's answer.
                            .disabled(isConnecting)
                            .accessibilityIdentifier("saved-server-\(account.host)")
                        }
                    }
                }

                #if DEBUG
                // For developers only, so not translated: in the String Catalog these would wait for German forever.
                Section {
                    Button {
                        address = "http://localhost:3000"
                        performConnect()
                    } label: {
                        Text(verbatim: "Use local dev server (localhost:3000)")
                    }
                } header: {
                    Text(verbatim: "Development")
                }
                #endif
            }
            .navigationTitle("Diderot")
            .toolbar {
                // When adding another server, Cancel returns to the saved sign-in.
                if session.hasAccounts {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { Task { await session.cancelAddingServer() } }
                            .disabled(isConnecting)
                            .accessibilityIdentifier("server-cancel")
                    }
                }
            }
            .onAppear { isFocused = true }
            .alert("Unencrypted connection", isPresented: $warnsUnencrypted) {
                Button("Connect Anyway", role: .destructive) { performConnect() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This server uses HTTP: your password and your session travel over the network unencrypted. Only continue in a network you trust, such as your own.")
            }
        }
    }

    /// Plain HTTP (iOS allows it only in the local network) asks first: the password would travel readable.
    private func connect() {
        guard !isConnecting else { return }
        if ServerURLNormalizer.normalize(address)?.scheme == "http" {
            warnsUnencrypted = true
        } else {
            performConnect()
        }
    }

    private func performConnect() {
        guard !isConnecting else { return }
        isConnecting = true
        errorMessage = nil
        Task {
            defer { isConnecting = false }
            do {
                try await session.connect(to: address)
            } catch {
                errorMessage = error.userMessage
            }
        }
    }
}
