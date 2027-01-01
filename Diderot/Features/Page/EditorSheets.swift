import SwiftUI
import DocmostKit

/// Insert/edit sheets for status, math and embed links. An active block stays active and gets focus back afterwards.
struct EditorSheetView: View {
    let model: DocumentModel
    let sheet: EditorSheet
    @State private var isRefused = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        content.alert("The change could not be applied.", isPresented: $isRefused) {}
    }

    @ViewBuilder private var content: some View {
        switch sheet {
        case .status(let target, let text, let color):
            StatusSheet(model: model, target: target, text: text, color: color, closeAfter: closeAfter)
        case .mathInline(let target, let latex):
            MathSheet(model: model, kind: .inline(target), latex: latex, closeAfter: closeAfter)
        case .date(let target, let day):
            DateSheet(model: model, target: target, day: day, closeAfter: closeAfter)
        case .mathBlock(let slot, let latex):
            MathSheet(model: model, kind: .block(slot), latex: latex, closeAfter: closeAfter)
        case .embed(let slot, let provider, let link):
            EmbedSheet(model: model, slot: slot, provider: provider, link: link, closeAfter: closeAfter)
        }
    }

    /// Closes the sheet after `write`, or keeps it open with what was typed and says so while the page can't take it: the
    /// engine is starting again, or a collaborator deleted the line, or rewrote it before the engine was back.
    private func closeAfter(_ write: () -> Void) {
        guard model.takes(sheet) else {
            isRefused = true
            return
        }
        write()
        dismiss()
    }
}

// MARK: - Status

/// Status as in the web client: short text and one of six colors.
private struct StatusSheet: View {
    let model: DocumentModel
    let target: EditorSheet.AtomTarget
    let closeAfter: (_ write: () -> Void) -> Void
    @State private var text: String
    @State private var color: String
    private let initial: (text: String, color: String)
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    static let colors: [(name: String, title: LocalizedStringKey)] = [
        ("gray", "Gray"), ("blue", "Blue"), ("green", "Green"), ("yellow", "Yellow"), ("red", "Red"), ("purple", "Purple"),
    ]

    init(model: DocumentModel, target: EditorSheet.AtomTarget, text: String, color: String,
         closeAfter: @escaping (_ write: () -> Void) -> Void) {
        self.model = model
        self.target = target
        self.closeAfter = closeAfter
        _text = State(initialValue: text)
        _color = State(initialValue: color)
        initial = (text, color)
    }

    private var isEditing: Bool { if case .edit = target { true } else { false } }
    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    Text(trimmed.isEmpty ? String(localized: "Status") : trimmed)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(StatusPalette.background(for: color), in: Capsule())
                        .foregroundStyle(StatusPalette.foreground(for: color))
                        .frame(maxWidth: .infinity)
                        .accessibilityHidden(true)
                }
                Section {
                    TextField("Status text", text: $text)
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(apply)
                        .accessibilityIdentifier("status-text")
                }
                Section("Color") {
                    HStack(spacing: 12) {
                        ForEach(Self.colors, id: \.name) { option in
                            Button {
                                color = option.name
                            } label: {
                                Circle()
                                    .fill(StatusPalette.background(for: option.name))
                                    .overlay(Circle().strokeBorder(StatusPalette.foreground(for: option.name).opacity(0.6)))
                                    .overlay {
                                        if color == option.name {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(StatusPalette.foreground(for: option.name))
                                        }
                                    }
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(option.title)
                            .accessibilityAddTraits(color == option.name ? .isSelected : [])
                            .accessibilityIdentifier("status-color-\(option.name)")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                if isEditing {
                    Section {
                        Button("Remove Status", role: .destructive) {
                            closeAfter { Task { await model.applyAtom(nil, type: "status", target: target) } }
                        }
                    }
                }
            }
            .navigationTitle("Status")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Done" : "Insert", action: apply)
                        .disabled(trimmed.isEmpty)
                        .accessibilityIdentifier("status-apply")
                }
            }
            .onAppear { focused = true }
        }
        // Full height from the start: at medium the keyboard covers the rest and the sheet then jumps up.
        .presentationDetents([.large])
        // Typed input closes only with Cancel; a swipe (say, to hide the keyboard) threw it away.
        .interactiveDismissDisabled(text != initial.text || color != initial.color)
    }

    private func apply() {
        guard !trimmed.isEmpty else { return }
        let node = PMNode(type: "status", attrs: ["text": .string(trimmed), "color": .string(color)])
        closeAfter { Task { await model.applyAtom(node, type: "status", target: target) } }
    }
}

// MARK: - Date

/// A date (Docmost 0.98) as the web's picker offers it: a calendar, with Today, and removing it.
private struct DateSheet: View {
    let model: DocumentModel
    let target: EditorSheet.AtomTarget
    let closeAfter: (_ write: () -> Void) -> Void
    @State private var selection: Date
    @Environment(\.dismiss) private var dismiss

    init(model: DocumentModel, target: EditorSheet.AtomTarget, day: CalendarDay,
         closeAfter: @escaping (_ write: () -> Void) -> Void) {
        self.model = model
        self.target = target
        self.closeAfter = closeAfter
        // The picker works in the device's calendar: the stored day as a local date.
        _selection = State(initialValue: day.start(in: .current))
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                DatePicker("Date", selection: $selection, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .accessibilityIdentifier("date-picker")
                Section {
                    Button("Today") { selection = .now }
                    Button("Remove Date", role: .destructive) {
                        closeAfter { Task { await model.applyAtom(nil, type: "date", target: target) } }
                    }
                }
            }
            .navigationTitle("Date")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: apply).accessibilityIdentifier("date-apply")
                }
            }
        }
        .presentationDetents([.large])
    }

    private func apply() {
        let day = JSONValue.string(CalendarDay(containing: selection).value)
        // A changed date keeps what else it had: its formatting, link or comment, and its other attributes.
        var node = PMNode(type: "date", attrs: ["date": day])
        if case .edit(_, _, let atom) = target {
            var attrs = atom.attrs ?? [:]
            attrs["date"] = day
            node = PMNode(type: "date", attrs: attrs, content: atom.content, marks: atom.marks, text: atom.text)
        }
        closeAfter { Task { await model.applyAtom(node, type: "date", target: target) } }
    }
}

// MARK: - Math

/// LaTeX equation with preview (KaTeX, as in the web client), inline or as a block.
private struct MathSheet: View {
    enum Kind {
        case inline(EditorSheet.AtomTarget)
        case block(EditorSheet.BlockSlot)
    }

    let model: DocumentModel
    let kind: Kind
    let closeAfter: (_ write: () -> Void) -> Void
    @State private var latex: String
    private let initialLatex: String
    /// Debounced preview so it doesn't reload on every keystroke.
    @State private var preview: String
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(model: DocumentModel, kind: Kind, latex: String, closeAfter: @escaping (_ write: () -> Void) -> Void) {
        self.model = model
        self.kind = kind
        self.closeAfter = closeAfter
        _latex = State(initialValue: latex)
        _preview = State(initialValue: latex)
        initialLatex = latex
    }

    private var isBlock: Bool { if case .block = kind { true } else { false } }
    private var isEditing: Bool {
        switch kind {
        case .inline(.edit), .block(.edit): true
        default: false
        }
    }
    private var trimmed: String { latex.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField("LaTeX, e.g. E = mc^2", text: $latex, axis: .vertical)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .lineLimit(1...8)
                        .focused($focused)
                        .accessibilityIdentifier("math-latex")
                }
                Section("Preview") {
                    if preview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Empty equation").foregroundStyle(.secondary)
                    } else {
                        WebIslandView(html: IslandHTML.math(preview, displayMode: isBlock), minHeight: 44)
                    }
                }
                if isEditing {
                    Section {
                        if case .block(.edit(let ref, let was)) = kind {
                            Button("Duplicate Equation") {
                                closeAfter { model.duplicateMathBlock(ref, was: was) }
                            }
                            // It copies the equation as the page has it, without what was typed here.
                            .disabled(latex != initialLatex)
                            .accessibilityIdentifier("math-duplicate")
                        }
                        Button("Delete Equation", role: .destructive) {
                            finish(with: nil)
                        }
                        .accessibilityIdentifier("math-delete")
                        // In this section it is in sight above the keyboard. Only while the formula is at its place: around
                        // another one there it would be another box.
                        if case .block(.edit(let ref, let was)) = kind, model.node(at: ref.path) == was {
                            ContainerActions(model: model, path: ref.path) { dismiss() }
                                // The sheet closes, and with it goes what was typed here.
                                .disabled(latex != initialLatex || !model.isEditable)
                        }
                    }
                }
            }
            .navigationTitle(isBlock ? "Math block" : "Math inline")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Done" : "Insert") { finish(with: trimmed) }
                        .disabled(trimmed.isEmpty)
                        .accessibilityIdentifier("math-apply")
                }
            }
            .task(id: latex) {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                preview = latex
            }
            .onAppear { focused = true }
        }
        // Full height from the start, as in StatusSheet.
        .presentationDetents([.large])
        .interactiveDismissDisabled(latex != initialLatex)
    }

    /// Applies the equation (`nil` deletes it).
    private func finish(with text: String?) {
        closeAfter {
            switch kind {
            case .inline(let target):
                let node = text.map { PMNode(type: "mathInline", attrs: ["text": .string($0)]) }
                Task { await model.applyAtom(node, type: "mathInline", target: target) }
            case .block(let slot):
                model.applyMathBlock(text, slot: slot)
            }
        }
    }
}

// MARK: - Embed

/// Embed link, validated as in the web client (the provider's pattern; any link for Iframe).
private struct EmbedSheet: View {
    let model: DocumentModel
    let slot: EditorSheet.BlockSlot
    let provider: EmbedProvider
    let closeAfter: (_ write: () -> Void) -> Void
    @State private var link: String
    private let initialLink: String
    @State private var isInvalid = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(model: DocumentModel, slot: EditorSheet.BlockSlot, provider: EmbedProvider, link: String,
         closeAfter: @escaping (_ write: () -> Void) -> Void) {
        self.model = model
        self.slot = slot
        self.provider = provider
        self.closeAfter = closeAfter
        _link = State(initialValue: link)
        initialLink = link
    }

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    TextField(String(localized: "Enter \(provider.name) link to embed"), text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($focused)
                        .submitLabel(.done)
                        .onSubmit(apply)
                        .accessibilityIdentifier("embed-link")
                } footer: {
                    if isInvalid {
                        Text("Invalid \(provider.name) embed link").foregroundStyle(.red)
                    } else {
                        Text("In the app the embed opens in the browser; on the web it is shown in the page.")
                    }
                }
            }
            // Provider name only: in German an "Embed …" title truncates between "Cancel" and "Embed link".
            .navigationTitle(provider.name)
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Embed link", action: apply)
                        .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                        .accessibilityIdentifier("embed-apply")
                }
            }
            .onChange(of: link) { _, _ in isInvalid = false }
            .onAppear { focused = true }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled(link != initialLink)
    }

    private func apply() {
        guard let valid = provider.validated(link, docmost098: model.dependencies.hasDocmost098Features) else {
            isInvalid = true
            return
        }
        closeAfter { model.applyEmbed(provider: provider, link: valid, slot: slot) }
    }
}
