import PhotosUI
import QuickLook
import SwiftUI
import DocmostKit

/// One detail-sheet field, name above value. Formulas and system fields stay read-only: the server computes them.
struct BaseFieldRow: View {
    let model: BaseModel
    let row: BaseRow
    let property: BaseProperty
    let editable: Bool
    let onPick: (BaseFieldPicker) -> Void
    let onOpenPage: (PageRef) -> Void

    private var value: JSONValue? { row.cells[property.id] }

    var body: some View {
        if editable {
            editor
        } else {
            readOnly
        }
    }

    private var readOnly: some View {
        stacked { display(onOpenPage: onOpenPage) }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("base-field-\(property.id)")
    }

    @ViewBuilder
    private var editor: some View {
        switch property.kind {
        case .checkbox:
            Toggle(isOn: Binding {
                value?.boolValue == true
            } set: { checked in
                Task { await model.setCell(rowId: row.id, propertyId: property.id, to: .bool(checked)) }
            }) {
                label
            }
            .accessibilityIdentifier("base-field-\(property.id)")
        case .select, .status, .multiSelect, .person:
            Button {
                onPick(property.kind == .person ? .people(property.id) : .choices(property.id))
            } label: {
                HStack {
                    stacked { display(onOpenPage: onOpenPage) }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("base-field-\(property.id)")
        case .page:
            HStack {
                Button {
                    onPick(.page(property.id))
                } label: {
                    // No tap action of its own: a tap opens the picker; the button next to it opens the page.
                    stacked { display() }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.primary)
                .accessibilityIdentifier("base-field-\(property.id)")
                if let id = value?.stringValue {
                    Button {
                        onOpenPage(model.pages[id] ?? PageRef(id: id))
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Open Page")
                    .accessibilityIdentifier("base-open-page-\(property.id)")
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        case .text, .url, .email, .number, .longText, .date, .file:
            stacked { inlineEditor }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("base-field-\(property.id)")
        case .formula, .createdAt, .lastEditedAt, .lastEditedBy, .createdBy, nil:
            readOnly
        }
    }

    @ViewBuilder
    private var inlineEditor: some View {
        switch property.kind {
        case .longText: BaseLongTextEditor(model: model, rowId: row.id, property: property, stored: value)
        case .date: BaseDateEditor(model: model, rowId: row.id, property: property, stored: value)
        case .file: BaseFileEditor(model: model, rowId: row.id, property: property, stored: value)
        default: BaseTextFieldEditor(model: model, rowId: row.id, property: property, stored: value, displayRow: row)
        }
    }

    private var label: some View {
        Label(property.name, systemImage: BaseLayout.symbol(for: property.kind))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
    }

    private func stacked<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            label
            content()
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    /// Read-only value (pills, people, formula …) or "—"; a linked page opens with `onOpenPage`.
    @ViewBuilder
    private func display(onOpenPage: ((PageRef) -> Void)? = nil) -> some View {
        if BaseLayout.hasValue(property, in: row) || property.kind == .checkbox || property.kind == nil {
            BaseCellView(property: property, row: row, users: model.users, pages: model.pages, style: .detail, onOpenPage: onOpenPage)
        } else {
            Text("—").foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Typed drafts

/// A database input's typed text and what it showed by itself (`baseDraft`): the stored value, or the text a failed save
/// didn't get to the server.
struct BaseDraft {
    var text = ""
    var original = ""

    /// Whether it differs from what it showed by itself; so does the stored value put back over a kept text.
    var isTyped: Bool { text != original }
}

/// What a database input's typed text saves as.
enum BaseDraftValue {
    /// The cell's new value; nil clears it.
    case value(JSONValue?)
    /// Not valid, with the message why: the input shows the stored value again.
    case invalid(String)
}

extension View {
    /// The draft handling of a database cell's text input: it shows the stored value, or the text a failed save didn't
    /// get to the server, and saves a change when the input loses focus, goes away or the app leaves. The save finishes
    /// in the background (`BackgroundWork`).
    func baseDraft(
        _ draft: Binding<BaseDraft>, focused: Bool, stored: String, model: BaseModel, rowId: String, propertyId: String,
        value: @escaping (String) -> BaseDraftValue
    ) -> some View {
        modifier(BaseDraftModifier(draft: draft, focused: focused, stored: stored, model: model, rowId: rowId,
                                   propertyId: propertyId, value: value))
    }
}

private struct BaseDraftModifier: ViewModifier {
    @Binding var draft: BaseDraft
    let focused: Bool
    let stored: String
    let model: BaseModel
    let rowId: String
    let propertyId: String
    let value: (String) -> BaseDraftValue
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onAppear(perform: showStored)
            .onChange(of: focused) { _, isFocused in
                if !isFocused { commit() }
            }
            .onChange(of: [stored, model.unsavedDraft(rowId: rowId, propertyId: propertyId)]) { _, _ in
                // Once typed in, the input wins. Until then it takes the newer value, also with the cursor in it: the next
                // letter saved the older one over it.
                guard !focused || !draft.isTyped else { return }
                showStored()
            }
            .onDisappear(perform: commit)
            // Typed but not yet committed when the app leaves: iOS may end it in the background before the input loses
            // focus. On the way there, in the app switcher, the text is only held.
            .onChange(of: scenePhase) { old, phase in
                switch phase {
                case .background: if focused { commit() }
                case .active: model.dropHeldInput(rowId: rowId, propertyId: propertyId)
                default: if old == .active, focused { hold() }
                }
            }
    }

    /// Typed in, or with a text a failed save kept: shown unchanged, it goes once more.
    private var needsSave: Bool { draft.isTyped || model.unsavedDraft(rowId: rowId, propertyId: propertyId) != nil }

    /// The stored value's own text stands for that value: read anew, it lost what the text leaves out (a number's eleventh
    /// decimal, a space at the end). Not a link's: Docmost refuses an older one without a scheme, which reading it adds.
    private var typedValue: BaseDraftValue {
        draft.text == stored && model.base?.property(id: propertyId)?.kind != .url
            ? .value(model.row(id: rowId)?.cells[propertyId]) : value(draft.text)
    }

    /// Not an emptied input (someone types it anew), nor one that isn't a value yet ("-").
    private func hold() {
        guard needsSave, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              case .value(let cellValue) = typedValue,
              let holding = model.holdInput(rowId: rowId, propertyId: propertyId, value: cellValue, typed: draft.text) else { return }
        BackgroundWork.run("Hold database field") { await holding.value }
    }

    /// The stored value, or the text a failed save didn't get to the server: it stays in the input, the next commit sends
    /// it again. A failed save used to put the old value back.
    private func showStored() {
        draft.text = model.unsavedDraft(rowId: rowId, propertyId: propertyId) ?? stored
        draft.original = draft.text
    }

    private func commit() {
        guard needsSave else {
            // Typed and taken back while a newer value came in, it still showed the older one.
            showStored()
            model.dropHeldInput(rowId: rowId, propertyId: propertyId)
            return
        }
        switch typedValue {
        case .invalid(let message):
            // Not the stored value over a kept text: the next commit would send it.
            showStored()
            model.toast = message
            model.dropHeldInput(rowId: rowId, propertyId: propertyId)
        case .value(let cellValue):
            draft.original = draft.text
            let model = model, rowId = rowId, propertyId = propertyId, typed = draft.text
            let held = model.heldInput(rowId: rowId, propertyId: propertyId)
            // Finished in the background too, when the app is leaving.
            BackgroundWork.run("Save database field") {
                await model.setCell(rowId: rowId, propertyId: propertyId, to: cellValue, typed: typed)
                // Still held where the device couldn't keep it for the server: until that has it.
                if let held, model.unsavedDraft(rowId: rowId, propertyId: propertyId) == nil {
                    await model.dropHeldInput(rowId: rowId, propertyId: propertyId, id: held)?.value
                }
            }
        }
    }
}

// MARK: - Text, URL, Email, Number

/// Single-line field; saves on losing focus or Return, if changed.
struct BaseTextFieldEditor: View {
    let model: BaseModel
    let rowId: String
    let property: BaseProperty
    let stored: JSONValue?
    let displayRow: BaseRow
    @State private var draft = BaseDraft()
    @FocusState private var focused: Bool

    private var kind: BaseProperty.Kind? { property.kind }

    private var storedText: String {
        kind == .number ? BaseValue.numberDraft(stored?.doubleValue) : (stored?.stringValue ?? "")
    }

    private var linkURL: URL? {
        guard let text = stored?.stringValue, !text.isEmpty else { return nil }
        switch kind {
        case .url: return BaseValue.openURL(text)
        case .email: return URL(string: "mailto:\(text)")
        default: return nil
        }
    }

    /// An empty URL field shows the format the server expects (web parity).
    private var placeholder: String {
        kind == .url ? "https://…" : String(localized: "Empty")
    }

    var body: some View {
        HStack(spacing: 8) {
            TextField(placeholder, text: $draft.text, axis: kind == .text ? .vertical : .horizontal)
                .focused($focused)
                .keyboardType(keyboard)
                .textInputAutocapitalization(kind == .text ? .sentences : .never)
                .autocorrectionDisabled(kind != .text)
                .submitLabel(.done)
                .onSubmit { focused = false }
                // Unfocused, a number shows its format (currency, percent, progress); the field behind stays tappable.
                .foregroundStyle(showsFormattedNumber ? Color.clear : Color.primary)
                .overlay(alignment: .leading) {
                    if showsFormattedNumber {
                        BaseCellView(property: property, row: displayRow, users: [:], pages: [:], style: .detail)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(Text(property.name))
                .accessibilityIdentifier("base-input-\(property.id)")
            if let linkURL, !focused {
                Link(destination: linkURL) {
                    Image(systemName: kind == .email ? "envelope" : "arrow.up.right.square")
                }
                .accessibilityLabel(kind == .email ? Text("Send Email") : Text("Open Link"))
            }
        }
        .onChange(of: draft.text) { old, text in
            // Text is single-line but wraps: Return ends the input (`SingleLineInput`), only while the user types.
            guard kind == .text, focused, draft.isTyped, let taken = SingleLineInput.taking(text, after: old) else { return }
            draft.text = taken.text
            if taken.endsInput { focused = false }
        }
        .baseDraft($draft, focused: focused, stored: storedText, model: model, rowId: rowId, propertyId: property.id, value: value)
    }

    private var showsFormattedNumber: Bool {
        kind == .number && !focused && stored?.doubleValue != nil && !draft.isTyped
            && model.unsavedDraft(rowId: rowId, propertyId: property.id) == nil
    }

    private var keyboard: UIKeyboardType {
        switch kind {
        // Digits with minus, comma and Return (`.decimalPad` has no minus key).
        case .number: .numbersAndPunctuation
        case .url: .URL
        case .email: .emailAddress
        default: .default
        }
    }

    private func value(_ text: String) -> BaseDraftValue {
        switch kind {
        case .number:
            switch BaseValue.parseNumber(text) {
            case .clear: .value(nil)
            case .value(let number): .value(BaseValue.number(number))
            case .invalid: .invalid(String(localized: "Not a number"))
            }
        case .url: .value(BaseValue.url(text))
        case .email: .value(BaseValue.email(text))
        default: .value(BaseValue.text(text))
        }
    }
}

// MARK: - Long Text

/// Multi-line field; saves on losing focus (trimmed; empty clears the cell).
struct BaseLongTextEditor: View {
    let model: BaseModel
    let rowId: String
    let property: BaseProperty
    let stored: JSONValue?
    @State private var draft = BaseDraft()
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Empty", text: $draft.text, axis: .vertical)
            .lineLimit(1...12)
            .focused($focused)
            .baseDraft($draft, focused: focused, stored: stored?.stringValue ?? "", model: model, rowId: rowId,
                       propertyId: property.id) { .value(BaseValue.longText($0)) }
            .accessibilityLabel(Text(property.name))
            .accessibilityIdentifier("base-input-\(property.id)")
    }
}

// MARK: - Date

/// The date's start with a remove button: its day, and its time where the property includes time on Docmost 0.98 (the
/// web's picker on older servers has days only). On 0.98 "End Date" makes it a range, with the end's own picker below
/// (`BaseValue.end`); the start keeps a later end when it moves (`BaseValue.date`). Older servers know no ranges.
struct BaseDateEditor: View {
    let model: BaseModel
    let rowId: String
    let property: BaseProperty
    let stored: JSONValue?
    /// "End Date" turned on for a day without an end: its end comes with the first pick.
    @State private var addingEnd = false

    private var kind: BaseDateKind { BaseDateKind(of: property) ?? .date }

    var body: some View {
        if let cell = BaseDateCell(stored) {
            let asObject = BaseValue.writesDateObject(onDocmost098: model.hasDocmost098Features, replacing: cell)
            let withTime = kind == .datetime && asObject
            let kind = kind, onDocmost098 = model.hasDocmost098Features
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    DatePicker("Date", selection: Binding {
                        BaseValue.pickerDate(cell, withTime: withTime)
                    } set: { picked in
                        change {
                            BaseValue.date(picked, kind: kind, replacing: BaseValue.dateToStart(server: $0, shown: cell, kind: kind),
                                           onDocmost098: onDocmost098)
                        }
                    }, displayedComponents: withTime ? [.date, .hourAndMinute] : .date)
                        .labelsHidden()
                        .accessibilityIdentifier("base-date-\(property.id)")
                    Spacer(minLength: 0)
                    Button {
                        addingEnd = false
                        Task { await model.setCell(rowId: rowId, propertyId: property.id, to: nil) }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove Date")
                    .accessibilityIdentifier("base-clear-\(property.id)")
                }
                if asObject {
                    let showsEnd = cell.end != nil || addingEnd
                    Toggle("End Date", isOn: Binding { showsEnd } set: { on in
                        addingEnd = on
                        change { BaseValue.endShown(on, kind: kind, of: $0 ?? cell) }
                    })
                    .font(.subheadline)
                    .accessibilityIdentifier("base-date-end-toggle-\(property.id)")
                    if showsEnd {
                        DatePicker("End", selection: Binding {
                            BaseValue.pickerDate(BaseDateCell(start: cell.end ?? cell.start), withTime: withTime)
                        } set: { picked in
                            change { BaseValue.end(picked, kind: kind, server: $0, shown: cell) }
                        }, displayedComponents: withTime ? [.date, .hourAndMinute] : .date)
                            .font(.subheadline)
                            .accessibilityIdentifier("base-date-end-\(property.id)")
                    }
                }
            }
        } else {
            Button("Add Date", systemImage: "calendar.badge.plus") {
                let today = BaseValue.today(kind: kind, onDocmost098: model.hasDocmost098Features)
                change { current in
                    // Someone else added one meanwhile. Not `current == nil ? today : nil`: see `BaseValue.endShown`.
                    if current != nil { return nil }
                    return today
                }
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("base-add-date-\(property.id)")
        }
    }

    /// `value`: the cell's new date from the one the server has, nil where nothing changes.
    private func change(_ value: @escaping @MainActor @Sendable (BaseDateCell?) -> JSONValue?) {
        Task { await model.changeDate(rowId: rowId, propertyId: property.id, value) }
    }
}

// MARK: - Files

/// Cell files: tap previews, minus removes; add from photos, camera or files.
struct BaseFileEditor: View {
    @Environment(AppSession.self) private var session
    @Environment(\.startDownload) private var startDownload
    let model: BaseModel
    let rowId: String
    let property: BaseProperty
    let stored: JSONValue?
    @State private var showsPhotoPicker = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showsCamera = false
    @State private var showsFileImporter = false
    @State private var previewURL: URL?
    @State private var downloading: Set<String> = []

    private struct FileEntry: Identifiable {
        let id: String
        let name: String
        let url: String?
        let size: Int?
    }

    private var files: [FileEntry] {
        (stored?.arrayValue ?? []).compactMap { value in
            guard let id = value["id"]?.stringValue else { return nil }
            return FileEntry(
                id: id, name: value["fileName"]?.stringValue ?? id, url: value["url"]?.stringValue, size: value["fileSize"]?.intValue
            )
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(files) { file in
                HStack(spacing: 10) {
                    Button {
                        // From the entry's sheet (`keepsDownloads`): closing it stops the download, scrolling this
                        // field away or opening a picker doesn't.
                        if let startDownload { startDownload(file.id) { await open(file) } } else { Task { await open(file) } }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "paperclip").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(file.name).lineLimit(2)
                                if let host = otherServer(of: file) {
                                    Text("From \(host). Tap to load.")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else if let size = file.size {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if startDownload?.isRunning(file.id) ?? downloading.contains(file.id) {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    .accessibilityIdentifier("base-file-\(file.id)")
                    Button {
                        remove(file)
                    } label: {
                        Image(systemName: "minus.circle.fill").foregroundStyle(.red)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(Text("Remove \(file.name)"))
                    .accessibilityIdentifier("base-remove-file-\(file.id)")
                }
            }
            Menu {
                Button("Photo Library", systemImage: "photo.on.rectangle") { showsPhotoPicker = true }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Take Photo", systemImage: "camera") { showsCamera = true }
                }
                Button("Choose File", systemImage: "folder") { showsFileImporter = true }
            } label: {
                Label("Add File", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("base-add-file-\(property.id)")
        }
        .photosPicker(isPresented: $showsPhotoPicker, selection: $photoItem, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            photoItem = nil
            upload { try await UploadFile.photo(item, server: $0) }
        }
        .linkFullScreenCover(isPresented: $showsCamera) {
            CameraPicker { data in
                await upload { try UploadFile.camera(data, server: $0) }.value
            } report: { model.toast = $0 }
            .ignoresSafeArea()
        }
        .fileImporter(isPresented: $showsFileImporter, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url):
                upload { try await UploadFile.file(at: url, server: $0) }
            case .failure(let error):
                model.toast = error.userMessage
            }
        }
        .quickLookPreview($previewURL)
    }

    /// Stages a file in the database's server folder (`UploadFile`) and adds it to the cell; a failure shows as a toast.
    /// The task tells whether the cell has it.
    @discardableResult
    private func upload(_ stage: @escaping @Sendable (URL) async throws -> UploadFile?) -> Task<Bool, Never> {
        BackgroundWork.run("Upload") {
            guard let server = model.serverURL else { return false }
            do {
                guard let file = try await stage(server) else { return false }
                return await model.attachFile(rowId: rowId, propertyId: property.id, file: file)
            } catch is CancellationError {
            } catch {
                model.toast = error.userMessage
            }
            return false
        }
    }

    private func remove(_ file: FileEntry) {
        Task { await model.removeFile(file.id, rowId: rowId, propertyId: property.id) }
    }

    /// The other server the file comes from, named before the tap (`RenderContext.otherServer`).
    private func otherServer(of file: FileEntry) -> String? {
        guard let server = session.server?.url, let url = BaseValue.fileURL(url: file.url, id: file.id, name: file.name, server: server)
        else { return nil }
        return RenderContext.otherServer(of: url, server: server)
    }

    /// Downloads through the authenticated session, then shows Quick Look; from another server after the entry named it
    /// (`otherServer`), without the token.
    private func open(_ file: FileEntry) async {
        guard let baseURL = session.server?.url, let ready = session.ready,
              let url = BaseValue.fileURL(url: file.url, id: file.id, name: file.name, server: baseURL)
        else { return }
        // Each file keeps its spinner while another one loads too; a second tap doesn't load it again.
        guard downloading.insert(file.id).inserted else { return }
        defer { downloading.remove(file.id) }
        do {
            previewURL = try await session.perform(on: ready) {
                try await TempFile.download(url, with: $0, server: baseURL, folder: ["attachments", file.id], name: file.name)
            }
        } catch is CancellationError {
            // The sheet closed.
        } catch {
            model.toast = error.userMessage
        }
    }
}
