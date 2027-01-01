import SwiftUI
import DocmostKit

/// New comment on the editor selection: creates it, then (as on the web) applies the `comment` mark with its ID.
/// The block stays active meanwhile (`DocumentModel.editsComment`) and gets focus back afterwards.
struct InlineCommentSheet: View {
    @Bindable var model: DocumentModel
    @Bindable var comments: PageComments
    @Environment(\.dismiss) private var dismiss
    /// Where the selection starts, in characters: sending marks the quote's occurrence closest to it.
    @State private var offset: Int?
    /// The selection runs over several blocks and stays meanwhile: sending marks it.
    @State private var marksSelection = false
    @State private var quote = ""
    @State private var errorMessage: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            ThemedForm {
                Section {
                    Text(quote)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1).fill(Color.yellow).frame(width: 3)
                        }
                        .accessibilityIdentifier("inline-comment-quote")
                }
                Section {
                    TextField("Add a comment", text: $comments.inlineDraft, axis: .vertical)
                        .lineLimit(3...8)
                        .focused($focused)
                        .accessibilityIdentifier("inline-comment-text")
                } footer: {
                    if let errorMessage {
                        Text(errorMessage).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("New Comment")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                // Not while sending: the comment would still be posted, its mark landing in whatever block is active
                // when the answer comes.
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).disabled(comments.isSendingInline)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: send) {
                        if comments.isSendingInline { ProgressView() } else { Text("Send") }
                    }
                    .disabled(comments.isSendingInline || quote.isEmpty || text.isEmpty)
                    .accessibilityIdentifier("inline-comment-send")
                }
            }
            .onAppear {
                if let text = model.selectedBlocksText {
                    marksSelection = true
                    quote = text
                } else if case .ranges(let ranges) = model.activeSelection.indices(in: model.activeText),
                   let first = ranges.ranges.first, let last = ranges.ranges.last, first.lowerBound < last.upperBound
                {
                    offset = model.activeText.characters.distance(from: model.activeText.startIndex, to: first.lowerBound)
                    quote = String(model.activeText[first.lowerBound..<last.upperBound].characters)
                }
                focused = true
            }
        }
        .partSheet()
        // Typed input closes only with Cancel, and never while sending.
        .interactiveDismissDisabled(comments.isSendingInline || !text.isEmpty)
    }

    private var text: String { comments.inlineDraft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func cancel() {
        comments.inlineDraft = ""
        Task { await comments.keepDraftNow() }
        dismiss()
    }

    private func send() {
        let sent = comments.inlineDraft, text = text
        guard !text.isEmpty, !comments.isSendingInline, !quote.isEmpty else { return }
        comments.isSendingInline = true
        errorMessage = nil
        Task {
            defer { comments.isSendingInline = false }
            do {
                // First: it would stand beside the next one.
                try await takeBack()
                // Asked before it goes out: a comment whose passage can't be marked points at nothing, for everyone.
                guard takesMark else {
                    errorMessage = String(localized: "The change could not be applied.")
                    return
                }
                // The server truncates the selection to 250 characters.
                let comment = try await comments.createInline(text: text, selection: String(quote.prefix(250)))
                // The engine ended, or the passage went, while it was going out: taken back, its text stays here.
                guard takesMark else {
                    comments.unmarked = comment
                    try await takeBack()
                    errorMessage = String(localized: "The change could not be applied.")
                    return
                }
                if marksSelection {
                    model.formatSelection(.set(.comment(id: comment.id, resolved: false)))
                } else if let range = passage(in: model.activeText) {
                    model.activeText.transform(updating: &model.activeSelection) { text in
                        text[range].docmost.comment = comment.id
                        text[range].docmost.commentResolved = nil
                    }
                    model.activeTextChanged()
                }
                // What was typed on after Send didn't go out: it stays. Not a word corrected meanwhile, which would leave the
                // comment just sent for the next passage.
                let now = comments.inlineDraft
                comments.inlineDraft = now.hasPrefix(sent) ? now.dropFirst(sent.count).trimmingCharacters(in: .whitespacesAndNewlines) : ""
                dismiss()
                await comments.keepDraftNow()
            } catch {
                errorMessage = error.userMessage
            }
        }
    }

    private func takeBack() async throws {
        guard let comment = comments.unmarked else { return }
        // Gone already: the server got it and only its answer was lost.
        do { try await comments.delete(comment) } catch APIError.notFound {}
        comments.unmarked = nil
    }

    /// Whether the passage can be marked now: the engine takes it, and the selection, or the passage in its line, is there.
    /// In the line as the page has it too: the text being edited keeps words that a collaborator deleted under the open
    /// sheet, and saved with the mark they would come back.
    private var takesMark: Bool {
        guard model.isEditable else { return false }
        if marksSelection { return model.selectedBlocksText?.isEmpty == false }
        guard let active = model.active, let line = model.node(at: active.ref.path) else { return false }
        return passage(in: model.activeText) != nil && passage(in: DocumentModel.editorText(from: line.children)) != nil
    }

    /// The passage the sheet was opened on, in the line's `text`.
    private func passage(in text: AttributedString) -> Range<AttributedString.Index>? {
        offset.flatMap { Self.passage(quote, near: $0, in: text) }
    }

    /// The occurrence of `quote` closest to `offset`: the selected one while the text is unchanged (its indices don't
    /// survive even an attribute change), the likeliest one after an edit; `nil` once the passage is gone.
    static func passage(_ quote: String, near offset: Int, in text: AttributedString) -> Range<AttributedString.Index>? {
        var best: (range: Range<AttributedString.Index>, distance: Int)?
        var start = text.startIndex
        while start < text.endIndex, let range = text[start...].range(of: quote) {
            let distance = abs(text.characters.distance(from: text.startIndex, to: range.lowerBound) - offset)
            if distance < best?.distance ?? .max { best = (range, distance) }
            start = text.characters.index(after: range.lowerBound)
        }
        return best?.range
    }
}
