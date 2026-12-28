import SwiftUI
import DocmostKit

/// The workspace's announcements for its admins, each as its bar looks: they write them, take them off the pages and
/// delete those.
struct AnnouncementsView: View {
    @Environment(AppSession.self) private var session
    @Environment(AnnouncementsStore.self) private var store
    @State private var announcements = RemoteValue<[Announcement]>()
    @State private var writes = false
    @State private var editing: Announcement?
    @State private var deleting: Announcement?
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: announcements.state, retry: load) { announcements in
            ThemedList {
                Section {
                    ForEach(announcements) { row($0) }
                } footer: {
                    Text("An announcement shows as a bar at the top. Only one shows at a time.")
                }
            }
            .refreshable { await load() }
            .overlay {
                if announcements.isEmpty {
                    ContentUnavailableView("No announcements", systemImage: "megaphone",
                                           description: Text("What you announce shows at the top for everyone in the workspace."))
                }
            }
        }
        .navigationTitle("Announcements")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            Button("New Announcement", systemImage: "plus") { writes = true }
                .accessibilityIdentifier("announcement-new")
        }
        .linkSheet(isPresented: $writes, onDismiss: { Task { await load() } }) { AnnouncementSheet(announcement: nil, serverURL: session.server?.url) }
        .linkSheet(item: $editing, onDismiss: { Task { await load() } }) { AnnouncementSheet(announcement: $0, serverURL: session.server?.url) }
        .toast($toast)
        .task { if announcements.value == nil { await load() } }
    }

    private func row(_ announcement: Announcement) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(announcement.title ?? "").lineLimit(2)
                    HStack(spacing: 4) {
                        switch announcement.status {
                        case "archived": Text("Archived")
                        case "scheduled": Text("Planned")
                        default: Text(announcement.endsAt.map { $0 < .now } == true ? "Ended" : "Showing")
                        }
                        if announcement.status != "archived" { times(announcement) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                menu(announcement)
            }
            AnnouncementBanner(announcement: announcement, serverURL: session.server?.url, dismiss: nil)
                .opacity(announcement.status == "archived" ? 0.5 : 1)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func times(_ announcement: Announcement) -> some View {
        let style = Date.FormatStyle.dateTime.day().month().hour().minute()
        if announcement.status == "scheduled", let startsAt = announcement.startsAt { Text("from \(startsAt, format: style)") }
        if let endsAt = announcement.endsAt { Text("until \(endsAt, format: style)") }
    }

    private func menu(_ announcement: Announcement) -> some View {
        Menu {
            Button("Edit", systemImage: "pencil") { editing = announcement }
            if announcement.status == "archived" {
                Button("Show Again", systemImage: "arrow.uturn.backward") { change(Endpoints.Announcements.unarchive(id: announcement.id)) }
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = announcement }
            } else {
                // The server deletes only an archived one.
                Button("Archive", systemImage: "archivebox") { change(Endpoints.Announcements.archive(id: announcement.id)) }
            }
        } label: {
            MoreLabel()
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("announcement-more-\(announcement.title ?? "")")
        // On the menu, not the list: iOS shows the confirmation as a popover from the view it's attached to.
        .confirmationDialog("Delete “\(announcement.title ?? "")”?",
                            isPresented: Binding(get: { deleting?.id == announcement.id }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { change(Endpoints.Announcements.delete(id: announcement.id)) }
        }
    }

    private func change(_ endpoint: Endpoint<NoContent>) {
        guard let ready = session.ready else { return }
        Task {
            do {
                _ = try await session.send(endpoint, on: ready)
            } catch APIError.server(status: 409, _) {
                toast = AnnouncementOverlap(canReplace: false).errorDescription
            } catch {
                toast = error.userMessage
            }
            await load()
        }
    }

    /// The list, and what Home shows of it.
    private func load() async {
        guard let ready = session.ready else { return }
        async let shown: Void = store.load()
        let failed = await announcements.load {
            try await Paginated.all { try await session.load(Endpoints.Announcements.list(cursor: $0), of: ready) }
        }
        await shown
        if let failed { toast = failed.userMessage }
    }
}

/// Another announcement has the time already.
private struct AnnouncementOverlap: LocalizedError {
    /// The one that starts later may end the other, unless that one has an end of its own.
    let canReplace: Bool

    var errorDescription: String? {
        canReplace ? String(localized: "Another announcement shows at that time.")
            : String(localized: "Another announcement shows at that time. Change its times or archive it first.")
    }
}

extension AnnouncementDraft {
    /// An end comes after the start, and a new one after now: an announcement that has run for days would end at once.
    /// `before`: the end it had, which may have passed.
    nonisolated func hasValidEnd(before: Date?, now: Date = .now) -> Bool {
        guard let endsAt else { return true }
        return endsAt > (startsAt ?? now) && (endsAt == before || endsAt > now)
    }
}

/// Writes an announcement, or changes one.
private struct AnnouncementSheet: View {
    let announcement: Announcement?
    /// What a link to a path leads to.
    let serverURL: URL?
    @Environment(AppSession.self) private var session
    @State private var draft: AnnouncementDraft
    @State private var text: AttributedString
    /// The message as it was. Saved without an edit it stays as the server has it: another one would show again to those
    /// who dismissed it.
    private let unchanged: JSONValue
    @State private var overlaps = false

    /// The type's color on the web.
    private static let colors = ["info": "blue", "success": "green", "warning": "yellow", "critical": "red", "neutral": "gray"]
    private static let textLimit = 500

    init(announcement: Announcement?, serverURL: URL?) {
        self.announcement = announcement
        self.serverURL = serverURL
        let text = AnnouncementStyle.text(announcement?.content, serverURL: serverURL, underlinesLinks: false)
        unchanged = AnnouncementStyle.content(of: text, serverURL: serverURL)
        _draft = State(initialValue: announcement.map(AnnouncementDraft.init) ?? AnnouncementDraft())
        _text = State(initialValue: text)
    }

    private var message: String { String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isComplete: Bool {
        !draft.title.trimmingCharacters(in: .whitespaces).isEmpty && draft.title.count <= 100
            && !message.isEmpty && message.count <= Self.textLimit
            && draft.hasValidEnd(before: announcement?.endsAt)
    }

    var body: some View {
        ChangeSheet(title: announcement == nil ? "New Announcement" : "Announcement", isComplete: isComplete, send: send) {
            Section {
                TextField("Title", text: $draft.title)
                    .accessibilityIdentifier("announcement-title")
            } footer: {
                Text("The title shows only in the list of announcements.")
            }
            Section("Message") {
                AnnouncementTextField(text: $text, serverURL: serverURL)
                if message.count > Self.textLimit {
                    Text("At most \(Self.textLimit) characters.").font(.caption).foregroundStyle(.red)
                }
            }
            Section {
                Picker("Kind", selection: $draft.type) {
                    Text("Info").tag("info")
                    Text("Success").tag("success")
                    Text("Warning").tag("warning")
                    Text("Critical").tag("critical")
                    Text("Neutral").tag("neutral")
                }
                .onChange(of: draft.type) { old, new in
                    if draft.color == Self.colors[old], let color = Self.colors[new] { draft.color = color }
                }
                Picker("Color", selection: $draft.color) {
                    ForEach(["blue", "green", "yellow", "red", "purple", "gray"], id: \.self) { Text(EditorText.colorTitle($0)).tag($0) }
                    Text("Black").tag("black")
                }
                Picker("Visible To", selection: $draft.audience) {
                    Text("Members").tag("members")
                    Text("Members and Public Pages").tag("everyone")
                }
                Toggle("Can Be Dismissed", isOn: $draft.isDismissible)
            }
            Section {
                time("Starts Later", $draft.startsAt, after: 0)
                time("Ends", $draft.endsAt, after: 86_400)
                if overlaps { Toggle("Take Its Place", isOn: $draft.replace).accessibilityIdentifier("announcement-replace") }
            } footer: {
                if overlaps { Text("The announcement that starts later then ends the other one.") }
            }
            // Agreed to for one announcement, at other times it may be another's place.
            .onChange(of: [draft.startsAt, draft.endsAt]) {
                overlaps = false
                draft.replace = false
            }
        }
    }

    @ViewBuilder
    private func time(_ title: LocalizedStringKey, _ date: Binding<Date?>, after seconds: TimeInterval) -> some View {
        Toggle(title, isOn: Binding { date.wrappedValue != nil } set: { isOn in
            date.wrappedValue = isOn ? max(draft.startsAt ?? .now, .now).addingTimeInterval(max(seconds, 3600)) : nil
        })
        if let shown = date.wrappedValue {
            DatePicker("Time", selection: Binding { shown } set: { date.wrappedValue = $0 })
        }
    }

    private func send() async throws {
        guard let ready = session.ready else { throw SwitchedServer() }
        var draft = draft
        draft.title = draft.title.trimmingCharacters(in: .whitespaces)
        let content = AnnouncementStyle.content(of: text, serverURL: serverURL)
        if content != unchanged { draft.content = content }
        do {
            _ = try await session.send(announcement.map { Endpoints.Announcements.update(id: $0.id, to: draft) } ?? Endpoints.Announcements.create(draft), on: ready)
        } catch APIError.server(status: 409, _) {
            overlaps = !draft.replace
            self.draft.replace = false
            throw AnnouncementOverlap(canReplace: overlaps)
        }
    }
}

/// The message with the formats an announcement may have.
private struct AnnouncementTextField: View {
    @Binding var text: AttributedString
    let serverURL: URL?
    @State private var selection = AttributedTextSelection()
    /// The passage that gets a link: the question for its address takes the selection away.
    @State private var linked: AttributedTextSelection?
    @State private var address = ""

    var body: some View {
        TextEditor(text: $text, selection: $selection)
            .frame(minHeight: 90)
            .accessibilityLabel("Message")
            .accessibilityIdentifier("announcement-message")
            .onChange(of: selection) { if let unlinked = EditorText.pastLink(selection, in: text) { selection = unlinked } }
        HStack(spacing: 20) {
            format("Bold", "bold", isOn: hasIntent(.stronglyEmphasized)) {
                EditorText.setIntent(.stronglyEmphasized, $1, in: &$0, base: .body)
            }
            format("Italic", "italic", isOn: hasIntent(.emphasized)) {
                EditorText.setIntent(.emphasized, $1, in: &$0, base: .body)
            }
            format("Underline", "underline", isOn: has { $0.underlineStyle != nil }) { $0.underlineStyle = $1 ? .single : nil }
            let isLink = has { $0.link != nil }
            Button("Link", systemImage: "link") {
                if isLink {
                    EditorText.transformRuns(of: &text, in: &selection) { $0.link = nil }
                } else {
                    address = ""
                    linked = selection
                }
            }
            .foregroundStyle(isLink ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            .disabled(!selectsText)
            .accessibilityAddTraits(isLink ? .isSelected : [])
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .alert("Link", isPresented: Binding { linked != nil } set: { if !$0 { linked = nil } }) {
            TextField("Link", text: $address, prompt: Text(verbatim: "https://"))
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Save", action: addLink).disabled(link == nil)
            Button("Cancel", role: .cancel) {}
        }
    }

    private var selectsText: Bool {
        if case .ranges(let ranges) = selection.indices(in: text) { return !ranges.isEmpty }
        return false
    }

    private func has(_ check: (AttributeContainer) -> Bool) -> Bool {
        switch selection.indices(in: text) {
        case .insertionPoint: check(selection.typingAttributes(in: text))
        case .ranges(let ranges): EditorText.allFormatted(text, in: ranges, check)
        }
    }

    /// Also from Cmd-B and Cmd-I, which set the font.
    private func hasIntent(_ intent: InlinePresentationIntent) -> Bool {
        has { ($0.inlinePresentationIntent ?? []).union(EditorText.fontIntents($0.font, base: .body)).contains(intent) }
    }

    private func format(_ title: LocalizedStringKey, _ symbol: String, isOn: Bool,
                        set: @escaping (inout AttributeContainer, Bool) -> Void) -> some View {
        Button(title, systemImage: symbol) {
            EditorText.transformRuns(of: &text, in: &selection) { set(&$0, !isOn) }
        }
        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The address typed, once it is one an announcement may have: the web's, an email's or a path on the server.
    private var link: URL? {
        let address = address.trimmingCharacters(in: .whitespaces)
        return AnnouncementStyle.link(address.hasPrefix("/") ? address : ContentLinkRouter.normalizedLink(address)?.absoluteString, serverURL: serverURL)
    }

    private func addLink() {
        guard var passage = linked, let link else { return }
        EditorText.transformRuns(of: &text, in: &passage) { $0.link = link }
        selection = passage
    }
}
