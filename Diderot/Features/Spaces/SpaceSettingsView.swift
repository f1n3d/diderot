import SwiftUI
import DocmostKit

struct SpaceSettingsRoute: Hashable {
    let spaceId: String
}

/// A space's settings, as the web's: its admins change them, everyone else reads them. A switch shows only where the
/// server's license has it.
struct SpaceSettingsView: View {
    let route: SpaceSettingsRoute
    @Environment(AppSession.self) private var session
    @Environment(SpacesStore.self) private var spaces
    @Environment(ContentChanges.self) private var changes
    @Environment(ReaderNavigation.self) private var navigation
    @State private var space = RemoteValue<Space>()
    @State private var runner: PageActionRunner?
    @State private var sheet: Sheet?
    @State private var asksToDelete = false
    /// One change at a time: each answer holds the whole space, and an older one must not come last.
    @State private var isChanging = false
    @State private var toast: String?

    private enum Sheet: Identifiable {
        case edit, homePage
        var id: Self { self }
    }

    var body: some View {
        AsyncContentView(state: space.state, retry: load) { space in
            if let ready = session.ready {
                ThemedList {
                    about(space)
                    Section {
                        NavigationLink(value: SpaceMembersRoute(spaceId: space.id, isManaged: space.isManaged)) {
                            LabeledContent("Members", value: space.memberCount.map { "\($0)" } ?? "")
                        }
                        .accessibilityIdentifier("space-members")
                    }
                    if space.isManaged {
                        if ready.hasDocmost098Features {
                            Section {
                                EditRow(title: "Home Page", value: space.homePage.map { PageTitle.display($0.title) } ?? String(localized: "None")) { sheet = .homePage }
                                    .accessibilityIdentifier("space-home")
                            } footer: {
                                Text("The page people see when they open this space.")
                            }
                        }
                        sharing(space, ready)
                        actions(space, ready)
                    }
                }
                .disabled(isChanging)
                .refreshable { await load() }
                .confirmsDeletion(of: space, isPresented: $asksToDelete, permanently: !ready.hasDocmost098Features) { delete(space) }
                .linkSheet(item: $sheet) { sheet in
                    switch sheet {
                    case .edit: SpaceSheet(space: space) { show($0) }
                    case .homePage:
                        HomePagePicker(space: space) { page in
                            change { Endpoints.Spaces.update(spaceId: space.id, homePageId: page) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Space Settings")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toast($toast)
        .modifier(OptionalPageActionSheets(runner: runner))
        // On every appearance: the members may have changed on their screen.
        .task {
            if runner == nil { runner = PageActionRunner(session: session, changes: changes) }
            await load()
        }
    }

    private func about(_ space: Space) -> some View {
        Section {
            Group {
                if space.isManaged {
                    IconPicker(hasImage: space.logo?.isEmpty == false, save: { try await changeIcon(of: space, to: $0) }, report: { toast = $0 }) {
                        SpaceLogoView(space: space, baseURL: session.server?.url, size: 72)
                    }
                } else {
                    SpaceLogoView(space: space, baseURL: session.server?.url, size: 72)
                }
            }
            .frame(maxWidth: .infinity)
            if space.isManaged {
                EditRow(title: "Name", value: space.name) { sheet = .edit }
                    .accessibilityIdentifier("space-name")
            } else {
                LabeledContent("Name", value: space.name)
            }
            if let description = space.description, !description.isEmpty {
                LabeledContent("Description", value: description)
            }
            LabeledContent("Address", value: "/s/\(space.slug)")
        }
    }

    @ViewBuilder
    private func sharing(_ space: Space, _ ready: ReadySession) -> some View {
        let workspace = ready.currentUser.workspace
        let offered = SpaceSwitch.allCases.filter { ready.entitlements.has($0.feature) }
        if !offered.isEmpty {
            Section {
                if offered.contains(.disablePublicSharing) {
                    row("Public Sharing", .disablePublicSharing, of: space, turnsOff: true, warning: SwitchRow.Warning(
                        turning: false, title: "Turn off public sharing?", button: "Turn Off",
                        message: "Every public link in this space stops working for good. Turning it on again doesn't bring them back."))
                        .disabled(workspace.isOn(.disablePublicSharing))
                }
                if offered.contains(.disableExport) {
                    row("Export Pages", .disableExport, of: space, turnsOff: true)
                        .disabled(workspace.isOn(.disableExport))
                }
                if offered.contains(.allowViewerComments) {
                    row("Viewers May Comment", .allowViewerComments, of: space)
                }
            } header: {
                Text("Sharing")
            } footer: {
                if workspace.isOn(.disablePublicSharing) {
                    Text("Public sharing is turned off for the whole workspace.")
                } else if workspace.isOn(.disableExport) {
                    Text("Export has been disabled at the workspace level.")
                }
            }
        }
    }

    /// `turnsOff`: the server keeps whether it is forbidden, the switch shows whether it is allowed.
    private func row(_ title: LocalizedStringKey, _ setting: SpaceSwitch, of space: Space, turnsOff: Bool = false, warning: SwitchRow.Warning? = nil) -> some View {
        SwitchRow(title: title, isOn: space.isOn(setting) != turnsOff, warning: warning, report: { toast = $0 }) {
            try await send(Endpoints.Spaces.update(spaceId: space.id, setting, isOn: $0 != turnsOff))
        }
        .accessibilityIdentifier("space-\(setting.rawValue)")
    }

    private func actions(_ space: Space, _ ready: ReadySession) -> some View {
        Section {
            if ExportPolicy.offReason(workspace: ready.currentUser.workspace, space: space) == nil {
                Button("Export Space…", systemImage: "arrow.down.doc") { runner?.pending = .exportSpace(space) }
                    .accessibilityIdentifier("space-export")
            }
            if ready.hasDocmost098Features, space.isPersonal != true {
                if space.isArchived {
                    Button("Restore Space", systemImage: "arrow.uturn.backward") {
                        change(done: "Space restored") { Endpoints.Spaces.unarchive(spaceId: space.id) }
                    }
                    .accessibilityIdentifier("space-archive")
                } else {
                    Button("Archive Space", systemImage: "archivebox") {
                        change(done: "Space archived") { Endpoints.Spaces.archive(spaceId: space.id) }
                    }
                    .accessibilityIdentifier("space-archive")
                }
            }
            Button("Delete Space…", systemImage: "trash", role: .destructive) { asksToDelete = true }
                .foregroundStyle(.red)
                .accessibilityIdentifier("space-delete")
        }
    }

    // MARK: - Changes

    private func load() async {
        guard let ready = session.ready else { return }
        let failed = await space.load { try await session.load(Endpoints.Spaces.info(spaceId: route.spaceId), of: ready) }
        if let failed { toast = failed.userMessage }
    }

    /// The server's answer shows here at once, and in the lists once they have loaded again.
    private func show(_ answer: Space) {
        space.show(space.value.map(answer.keeping) ?? answer)
        Task { await spaces.load() }
    }

    private func send(_ endpoint: Endpoint<Space>) async throws {
        guard let ready = session.ready else { throw SwitchedServer() }
        isChanging = true
        defer { isChanging = false }
        show(try await session.send(endpoint, on: ready))
    }

    private func change(done: String.LocalizationValue? = nil, _ endpoint: @escaping () -> Endpoint<Space>) {
        Task {
            do {
                try await send(endpoint())
                if let done { toast = String(localized: done) }
            } catch {
                toast = error.userMessage
            }
        }
    }

    private func changeIcon(of space: Space, to file: CoverImage.File?) async throws {
        guard let ready = session.ready else { throw SwitchedServer() }
        isChanging = true
        defer { isChanging = false }
        if let file {
            try await session.perform(on: ready) {
                try await $0.uploadIcon(.spaceIcon, spaceId: space.id, fileName: file.fileName, mimeType: file.mimeType, data: file.data)
            }
        } else {
            _ = try await session.send(Endpoints.Attachments.removeIcon(.spaceIcon, spaceId: space.id), on: ready)
        }
        // Only the server knows the image's new name.
        guard let answer = try? await session.send(Endpoints.Spaces.info(spaceId: space.id), on: ready) else { throw SavedUnseen() }
        show(answer)
    }

    private func delete(_ space: Space) {
        guard let ready = session.ready else { return }
        isChanging = true
        Task {
            defer { isChanging = false }
            do {
                _ = try await session.send(Endpoints.Spaces.delete(spaceId: space.id), on: ready)
                // The space's own screen can lie below this one.
                navigation.path = NavigationPath()
                await spaces.load()
            } catch {
                toast = error.userMessage
            }
        }
    }
}

extension View {
    /// Asks before a space goes. `permanently`: nothing brings it back, so its name has to be typed.
    func confirmsDeletion(of space: Space, isPresented: Binding<Bool>, permanently: Bool, delete: @escaping () -> Void) -> some View {
        modifier(SpaceDeletion(space: space, isPresented: isPresented, permanently: permanently, delete: delete))
    }
}

struct SpaceDeletion: ViewModifier {
    let space: Space
    @Binding var isPresented: Bool
    let permanently: Bool
    let delete: () -> Void
    @State private var typed = ""

    func body(content: Content) -> some View {
        content
            .alert("Delete “\(space.name)”?", isPresented: $isPresented) {
                if permanently {
                    TextField("Name of the space", text: $typed).autocorrectionDisabled()
                }
                Button(permanently ? "Delete Permanently" : "Delete", role: .destructive, action: delete)
                    .disabled(permanently && !Self.names(typed, space.name))
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(permanently ? "The space, its pages and its files are deleted for good. Type its name to go on."
                     : "The space and its pages disappear for everyone. The workspace's admins can restore it from the deleted spaces.")
            }
            .onChange(of: isPresented) { typed = "" }
    }

    /// Whether `typed` names the space. Quotes, dashes and spaces don't count: iOS turns those typed into others.
    nonisolated static func names(_ typed: String, _ name: String) -> Bool {
        func letters(_ text: String) -> String { text.filter { !$0.isPunctuation && !$0.isWhitespace } }
        return !typed.isEmpty && letters(typed) == letters(name)
    }
}

/// Makes a space, or changes the name, address and description of `space`.
struct SpaceSheet: View {
    let space: Space?
    let saved: (Space) -> Void
    @Environment(AppSession.self) private var session
    @State private var name = ""
    @State private var slug = ""
    @State private var description = ""
    /// Until the person types an address, it follows the name.
    @State private var ownSlug = false

    var body: some View {
        let name = name.trimmingCharacters(in: .whitespaces)
        ChangeSheet(title: space == nil ? "New Space" : "Space", isComplete: name.count >= 2 && SpaceSlug.isValid(slug)) {
            guard let ready = session.ready else { throw SwitchedServer() }
            let endpoint = if let space {
                Endpoints.Spaces.update(spaceId: space.id, name: name, slug: slug == space.slug ? nil : slug, description: description)
            } else {
                Endpoints.Spaces.create(name: name, slug: slug, description: description)
            }
            saved(try await session.send(endpoint, on: ready))
        } fields: {
            Section {
                TextField("Name", text: $name).accessibilityIdentifier("space-name-field")
                TextField("Description", text: $description, axis: .vertical).lineLimit(1...4)
            }
            Section {
                TextField("Address", text: Binding { slug } set: { typed in
                    if typed != slug { ownSlug = true }
                    slug = typed
                })
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("space-slug")
            } header: {
                Text("Address")
            } footer: {
                Text(space == nil ? "Letters, digits, hyphens and underscores." : "Letters, digits, hyphens and underscores. Links to the space with the old address stop working.")
            }
        }
        .onChange(of: self.name) { if space == nil, !ownSlug { slug = SpaceSlug.suggestion(for: self.name) } }
        .onAppear {
            guard let space, slug.isEmpty else { return }
            self.name = space.name
            slug = space.slug
            description = space.description ?? ""
        }
    }
}

nonisolated enum SpaceSlug {
    /// What the server takes: 2 to 100 of these characters, starting with a letter or digit.
    static func isValid(_ slug: String) -> Bool {
        (2...100).contains(slug.count) && slug.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_\-]*/) != nil
    }

    /// An address made of a name: "Über uns 2" gives "uber-uns-2".
    static func suggestion(for name: String) -> String {
        let latin = name.applyingTransform(.toLatin, reverse: false)?.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")) ?? name
        return String(latin.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-").prefix(100))
    }
}

/// Picks the space's home page among its pages, or takes it back.
private struct HomePagePicker: View {
    let space: Space
    let pick: (String?) -> Void
    @Environment(AppSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var pages = BasePickerSearch<SearchSuggestions.PageSuggestion>()

    var body: some View {
        NavigationStack {
            ThemedList {
                if space.homePage != nil {
                    Button("Remove Home Page", systemImage: "xmark", role: .destructive) { choose(nil) }
                        .accessibilityIdentifier("home-page-remove")
                }
                Section {
                    ForEach(pages.results) { page in
                        ChoiceRow(isChosen: page.id == space.homePage?.id) { choose(page.id) } label: {
                            HStack(spacing: 8) {
                                PageIconView(icon: page.icon)
                                Text(PageTitle.display(page.title))
                            }
                        }
                        .accessibilityIdentifier("home-page-\(page.id)")
                    }
                    if let error = pages.searchError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    } else if pages.results.isEmpty, !pages.isLoading {
                        Text("No pages found").foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search pages"))
            .task(id: query) {
                await pages.load(query) { query in
                    // The server puts the space's pages first and others after them.
                    let found = try await session.send(Endpoints.Search.suggest(
                        query: query.trimmingCharacters(in: .whitespaces), users: false, spaceId: space.id, limit: 25))
                    return (found.pages ?? []).filter { $0.spaceId == space.id }
                }
            }
            .navigationTitle("Home Page")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func choose(_ pageId: String?) {
        pick(pageId)
        dismiss()
    }
}
