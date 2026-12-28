import SwiftUI

/// Red error line in a form; shows nothing without a message.
struct FormErrorSection: View {
    let message: String?

    var body: some View {
        if let message {
            Section {
                Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
        }
    }
}

/// Label of a submit button with a trailing spinner while it works.
struct BusyLabel: View {
    let title: LocalizedStringKey
    let isBusy: Bool

    var body: some View {
        HStack {
            Text(title)
            if isBusy {
                Spacer()
                ProgressView()
            }
        }
    }
}

/// A value that opens its editor when tapped.
struct EditRow: View {
    let title: LocalizedStringKey
    let value: String
    let edit: () -> Void

    var body: some View {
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
    }
}

/// A switch the server keeps. It shows the new state while that is on its way, and the old one again if it is refused.
struct SwitchRow: View {
    /// Asked before the switch turns to `turning`, for what can't be undone.
    struct Warning {
        let turning: Bool
        let title: LocalizedStringKey
        let button: LocalizedStringKey
        let message: LocalizedStringKey
    }

    let title: LocalizedStringKey
    let isOn: Bool
    var warning: Warning?
    /// Says why the server refused it.
    let report: (String) -> Void
    let save: (Bool) async throws -> Void
    @State private var pending: Bool?
    @State private var asks = false

    var body: some View {
        Toggle(title, isOn: Binding { pending ?? isOn } set: { isOn in
            if warning?.turning == isOn { asks = true } else { send(isOn) }
        })
        .disabled(pending != nil)
        .confirmationDialog(warning?.title ?? "", isPresented: $asks, titleVisibility: .visible) {
            if let warning {
                Button(warning.button, role: .destructive) { send(warning.turning) }
            }
        } message: {
            if let warning { Text(warning.message) }
        }
    }

    private func send(_ isOn: Bool) {
        pending = isOn
        Task {
            defer { pending = nil }
            do { try await save(isOn) } catch { report(error.userMessage) }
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
