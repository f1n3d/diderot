import SwiftUI
import AVKit
import PDFKit
import QuickLook
import DocmostKit

// MARK: - Placement

/// Media as the web places it: as wide as its `width` (points, or percent of the column) and no wider than the column,
/// at its alignment. Beside narrow media the taps go to the page.
struct MediaPlacement: ViewModifier {
    let width: Length?
    let align: MediaAlign
    @State private var availableWidth: CGFloat = 0

    func body(content: Content) -> some View {
        HStack {
            if align != .left { Spacer(minLength: 0) }
            // At most, not exactly: a column that gets narrower (a rotation, a smaller window) would leave it wider.
            content.frame(maxWidth: Self.width(width, in: availableWidth))
            if align != .right { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
    }

    /// The width from the attribute, capped at the available width; nil before that is measured.
    static func width(_ width: Length?, in available: CGFloat) -> CGFloat? {
        guard available > 0 else { return nil }
        switch width {
        case .points(let points) where points > 0: return min(CGFloat(points), available)
        case .percent(let percent): return available * CGFloat(min(max(percent, 5), 100)) / 100
        // No width, or none to use (zero, negative).
        default: return available
        }
    }
}

// MARK: - Math, Mermaid, diagrams

struct MathBlockView: View {
    let latex: String

    var body: some View {
        WebIslandView(html: IslandHTML.math(latex, displayMode: true), minHeight: 48)
            .accessibilityLabel("Math: \(latex)")
    }
}

struct MermaidView: View {
    let code: String
    @Environment(\.appTheme) private var theme
    @Environment(\.selectBlock) private var selectBlock
    @State private var showsSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WebIslandView(html: IslandHTML.mermaid(code, theme: theme), minHeight: 80)
                .accessibilityLabel("Mermaid diagram")
                .accessibilityActions {
                    if let selectBlock { Button("Edit") { selectBlock() } }
                }
                // While editing, a tap opens the code: above the web view, which would otherwise take it.
                .overlay {
                    if let selectBlock {
                        Color.clear.contentShape(Rectangle()).onTapGesture { selectBlock() }.accessibilityHidden(true)
                    }
                }
            Button(showsSource ? "Hide source" : "Show source") { showsSource.toggle() }
                .font(.caption)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            if showsSource {
                CodeBlockView(language: "mermaid", code: code)
            }
        }
    }
}

/// Draw.io and Excalidraw diagrams are stored as SVG behind the API.
struct DiagramView: View {
    let media: MediaBlock
    @Environment(\.renderContext) private var context
    @Environment(\.selectBlock) private var selectBlock
    /// The island's page, built once from the file: a run of the body only passes it on.
    @State private var html: String?
    /// The drawing's own width (`IslandHTML.svgWidth`): it shows at that width where its block sets none, as on the web.
    @State private var naturalWidth: Double?
    @State private var standIn = MediaStandIn.loading
    @State private var gate = MediaGate()

    var body: some View {
        Group {
            if let html {
                // Its height by its address, which changes with the drawing: not by a page of some MB to hash.
                WebIslandView(html: html, heightKey: media.src, minHeight: 80)
                    .accessibilityLabel(media.alt ?? media.name ?? String(localized: "Diagram"))
                    .opensFullScreen(ViewerMedia(src: media.src, title: media.name, isDiagram: true))
            } else {
                MediaStandInCard(standIn: standIn, icon: "pencil.and.outline", title: media.name ?? media.kind.title,
                                 failure: String(localized: "Diagram could not be loaded."), size: media.size, gate: $gate)
                    .selectableByVoiceOver(selectBlock)
            }
        }
        .modifier(MediaPlacement(width: media.width ?? naturalWidth.map(Length.points), align: media.align))
        .task(id: gate) { await load() }
        // While editing, a tap selects the diagram, as the image (`ContentImageView`), also one that didn't load: its menu
        // deletes it. A double tap shows it full screen (`opensFullScreen`).
        .simultaneousGesture(TapGesture().onEnded { selectBlock?() }, including: selectBlock == nil ? .subviews : .all)
    }

    private func load() async {
        // Back from another page: keep the diagram instead of reloading.
        guard html == nil else { return }
        guard let loader = context.mediaLoader, let url = context.mediaURL(media.src) else { return standIn = .failed(reason: nil) }
        if let waits = gate.standIn(before: url, in: context) { return standIn = waits }
        if gate.stillWaits(standIn) { return }
        let isUnreadable = gate.retriesUnreadable(standIn)
        standIn = .loading
        do {
            if isUnreadable { await loader.forget(url) }
            let data = try await loader.data(for: url, maxBytes: gate.maxBytes)
            guard let diagram = await IslandHTML.diagram(from: data) else { throw MediaUnreadable() }
            naturalWidth = diagram.width
            html = diagram.html
        } catch {
            // Scrolling past or opening another page cancels the download; it starts again on return.
            if let failed = MediaGate.standIn(after: error) { standIn = failed }
        }
    }
}

// MARK: - Video / Audio

struct VideoBlockView: View {
    let media: MediaBlock
    @Environment(\.renderContext) private var context
    @Environment(\.selectBlock) private var selectBlock
    @Environment(\.isSelectedBlock) private var isSelected
    @State private var player: AVPlayer?
    /// The server didn't answer for the file, or it is a playlist.
    @State private var isUnavailable = false
    @State private var loadsFromOtherServer = false

    var body: some View {
        Group {
            if player == nil, let url = context.mediaURL(media.src), !context.loadsByItself(url), !loadsFromOtherServer {
                OtherServerCard(icon: media.kind == .audio ? "waveform" : "video", title: media.name ?? media.kind.title, url: url) {
                    loadsFromOtherServer = true
                }
            } else if !isUnavailable, context.mediaURL(media.src) != nil {
                // Without a player while the server is asked for the type: the page keeps its height.
                VideoPlayer(player: player)
                    .aspectRatio(media.kind == .audio ? nil : 16 / 9, contentMode: .fit)
                    .frame(height: media.kind == .audio ? 64 : nil)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                PlaceholderCard(icon: media.kind == .audio ? "waveform" : "video", title: media.name ?? media.kind.title,
                                detail: String(localized: "Media unavailable."))
            }
        }
        // While editing, a tap selects the video or the audio, as on the web, and its menu shows (`BlockMenu`); once it is
        // selected its player takes the taps, and so does the button of one from another server.
        .overlay {
            if let selectBlock, !isSelected {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { selectBlock() }
                    .accessibilityElement()
                    .accessibilityLabel(media.alt ?? media.name ?? media.kind.title)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(media.kind == .audio ? Text("Shows the audio's actions") : Text("Shows the video's actions"))
                    .accessibilityAction { selectBlock() }
            }
        }
        .modifier(MediaPlacement(width: media.width, align: media.align))
        .task(id: "\(media.src ?? "")|\(loadsFromOtherServer)") {
            // Back from another page: keep the player where it paused; retry one that failed to load (offline).
            guard let url = context.mediaURL(media.src), context.loadsByItself(url) || loadsFromOtherServer,
                  player?.currentItem?.status == .failed || (player?.currentItem?.asset as? AVURLAsset)?.url != url else { return }
            var options: [String: Any] = [:]
            if context.isOnServer(url) {
                let type = try? await context.perform { try await $0.contentType(of: url) }
                // The page was left: back on it, it asks again.
                if Task.isCancelled { return }
                isUnavailable = type.map { Self.isPlaylist(url, type: $0) } ?? true
                if isUnavailable { return }
                // References in a movie file are limited to the server's host.
                options[AVURLAssetReferenceRestrictionsKey] = AVAssetReferenceRestrictions.forbidAll.rawValue
            }
            if let cookie = context.authCookie(for: url) {
                // The server checks the cookie before the bearer header; AVFoundation can't set custom headers.
                options[AVURLAssetHTTPCookiesKey] = [cookie]
            }
            let asset = AVURLAsset(url: url, options: options)
            AVAudioSession.preparePlayback()
            player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        }
        .onDisappear { player?.pause() }
    }

    /// Whether AVFoundation takes a file for a playlist, which only lists the files to play. It goes by the address's ending
    /// or the type (tried on iOS 27.0 with about 1,000 endings and 1,000 types, January 1, 2027).
    nonisolated static func isPlaylist(_ url: URL, type: String) -> Bool {
        // By code point: some letters make one character with the dot after them. An address that can't be decoded counts
        // as one, too.
        guard let ending = url.path(percentEncoded: false).unicodeScalars.split(whereSeparator: { $0 == "." || $0 == "/" }).last else { return true }
        return ["m3u8", "m3u", "pls", "movpkg"].contains(String(ending).lowercased())
            || ["mpegurl", "scpls"].contains { type.lowercased().contains($0) }
    }
}

extension AVAudioSession {
    /// Audio and video in pages play with the Ring/Silent switch on, as in Safari: the default category (`.soloAmbient`)
    /// muted them. Only the category is set: other apps' audio stops once a player starts, as before, not here.
    static func preparePlayback() {
        let session = sharedInstance()
        guard session.category != .playback else { return }
        do {
            try session.setCategory(.playback)
        } catch {
            AppLog.ui.error("Audio session not set for playback: \(error.localizedDescription, privacy: .public)")
        }
    }
}

// MARK: - PDF

struct PDFBlockView: View {
    let media: MediaBlock
    @Environment(\.renderContext) private var context
    @Environment(\.presentFromPage) private var presentFromPage
    @Environment(\.selectBlock) private var selectBlock
    @State private var document: PDFDocument?
    @State private var standIn = MediaStandIn.loading
    @State private var gate = MediaGate()
    @State private var showsFullScreen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let document {
                // A tap opens the full-screen view, also on a link: links open there. While editing, a tap selects the
                // PDF, as on the web, and "Open" shows it full screen; the preview keeps its own scrolling and zooming.
                let preview = PDFKitView(document: document, followsLinks: false)
                    .frame(height: 360)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.themeLine))
                if let selectBlock {
                    preview.simultaneousGesture(TapGesture().onEnded { selectBlock() })
                } else {
                    preview.onTapGesture { openFullScreen() }
                }
                HStack {
                    Label(media.name ?? "PDF", systemImage: "doc.richtext").font(.caption).foregroundStyle(.secondary)
                        // VoiceOver's way to its menu: activating the preview goes to the PDF, not to the tap that selects it.
                        .selectableByVoiceOver(selectBlock)
                    Spacer()
                    Button("Open") { openFullScreen() }.font(.caption).accessibilityIdentifier("pdf-open")
                }
            } else {
                // Also one that didn't load: its menu deletes it.
                MediaStandInCard(standIn: standIn, icon: "doc.richtext", title: media.name ?? "PDF",
                                 failure: String(localized: "PDF could not be loaded."), size: media.size, gate: $gate)
                    .simultaneousGesture(TapGesture().onEnded { selectBlock?() }, including: selectBlock == nil ? .subviews : .all)
                    .selectableByVoiceOver(selectBlock)
            }
        }
        .task(id: gate) { await load() }
        .linkSheet(isPresented: $showsFullScreen) {
            if let document { PDFFullScreen(document: document, name: media.name ?? "PDF") }
        }
    }

    /// From the page where it can (`blockPresentations`): a block above, from a collaborator, makes this view anew, and
    /// the full screen closed.
    private func openFullScreen() {
        guard let document else { return }
        let name = media.name ?? "PDF"
        if let presentFromPage {
            presentFromPage(.modal(BlockSheet(id: "pdf:\(media.src ?? "")") { AnyView(PDFFullScreen(document: document, name: name)) }))
        } else {
            showsFullScreen = true
        }
    }

    private func load() async {
        // Back from another page: keep the PDF at its current page instead of reloading.
        guard document == nil else { return }
        guard let loader = context.mediaLoader, let url = context.mediaURL(media.src) else { return standIn = .failed(reason: nil) }
        if let waits = gate.standIn(before: url, in: context) { return standIn = waits }
        if gate.stillWaits(standIn) { return }
        let isUnreadable = gate.retriesUnreadable(standIn)
        standIn = .loading
        do {
            // From its file, opened off the main thread: a large PDF took the app's memory and held the page up.
            if isUnreadable { await loader.forget(url) }
            let file = try await loader.file(for: url, maxBytes: gate.maxBytes)
            guard let pdf = await MediaLoader.pdf(at: file) else { throw MediaUnreadable() }
            document = pdf
        } catch {
            // Scrolling past or opening another page cancels the download; it starts again on return.
            if let failed = MediaGate.standIn(after: error) { standIn = failed }
        }
    }
}

/// A PDF full screen, its name as the title.
private struct PDFFullScreen: View {
    let document: PDFDocument
    let name: String

    var body: some View {
        NavigationStack {
            PDFKitView(document: document)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(name)
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A PDF whose links open like those on the page (PDFKit would hand any of them to the system itself).
struct PDFKitView: UIViewRepresentable {
    let document: PDFDocument
    var followsLinks = true

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = document
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        context.coordinator.openURL = followsLinks ? context.environment.openURL : nil
    }

    final class Coordinator: NSObject, PDFViewDelegate {
        var openURL: OpenURLAction?

        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            openURL?(url)
        }
    }
}

// MARK: - Attachments

struct AttachmentBlockView: View {
    let media: MediaBlock
    @Environment(\.renderContext) private var context
    @Environment(\.presentFromPage) private var presentFromPage
    @Environment(\.startDownload) private var startDownload
    @Environment(\.selectBlock) private var selectBlock
    @State private var localURL: URL?
    @State private var isDownloading = false
    @State private var errorMessage: String?

    /// The file the card loads, for the page's downloads (`startDownload`).
    private var file: String { media.attachmentId ?? media.src ?? "" }

    var body: some View {
        let card = PlaceholderCard(icon: "paperclip", title: media.name ?? String(localized: "Attachment"), detail: detail, titleLineLimit: 2) {
            if startDownload?.isRunning(file) ?? isDownloading {
                ProgressView()
            } else {
                Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
            }
        }
        Group {
            // While editing, a tap selects it, as on the web, and its menu downloads it; a double tap opens it.
            if let selectBlock {
                card.selectsBlock(selectBlock, hint: Text("Shows the attachment's actions"), open: Text("Open"), start)
            } else {
                Button(action: start) { card }.buttonStyle(.plain)
            }
        }
        .accessibilityIdentifier("attachment-card")
        .quickLookPreview($localURL)
    }

    private func start() {
        // From the page where it can (`keepsDownloads`): leaving the page stops the download, and this view made anew (a
        // collaborator's block above) doesn't. The new one shows it and doesn't start it again.
        if let startDownload { startDownload(file) { await open() } } else { Task { await open() } }
    }

    private var detail: String {
        // From another server, named before the tap downloads it (`RenderContext.otherServer`).
        if let url = context.mediaURL(media.src), let host = context.otherServer(of: url) {
            return [String(localized: "From \(host). Tap to load."), errorMessage].compactMap(\.self).joined(separator: " · ")
        }
        var parts: [String] = []
        if let size = media.size {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if let errorMessage { parts.append(errorMessage) }
        return parts.isEmpty ? String(localized: "Tap to download") : parts.joined(separator: " · ")
    }

    private func open() async {
        // A second tap while the file loads doesn't load it again.
        guard context.canRequest, !isDownloading, let server = context.baseURL, let url = context.mediaURL(media.src) else { return }
        isDownloading = true
        errorMessage = nil
        defer { isDownloading = false }
        do {
            let folder = ["attachments", media.attachmentId ?? UUID().uuidString], name = media.name ?? url.lastPathComponent
            let file = try await context.perform { try await TempFile.download(url, with: $0, server: server, folder: folder, name: name) }
            // From the page where it can (`blockPresentations`): a block above, from a collaborator, makes this view anew,
            // and the preview closed.
            if let presentFromPage { presentFromPage(.quickLook(file)) } else { localURL = file }
        } catch is CancellationError {
            // The page was left: back on it, the card asks for a tap as before.
        } catch {
            errorMessage = error.userMessage
        }
    }
}

/// A file another client is still uploading, as the web shows it: its name beside a spinner, and nothing to open until
/// the file is there. A PDF said it could not be loaded, which a tap couldn't help. If the uploader's tab closed
/// mid-upload, the web too shows it uploading for good: while editing, a tap selects it, as the other files, and its
/// menu deletes it.
struct UploadingCard: View {
    let media: MediaBlock
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        PlaceholderCard(icon: icon, title: title, detail: size, titleLineLimit: 2) {
            ProgressView()
        }
        .simultaneousGesture(TapGesture().onEnded { selectBlock?() }, including: selectBlock == nil ? .subviews : .all)
        .accessibilityElement(children: .combine)
        .selectableByVoiceOver(selectBlock)
    }

    private var title: String {
        media.name.map { String(localized: "Uploading \($0)…") } ?? String(localized: "Uploading file…")
    }

    /// An attachment's, which the web puts in with the name.
    private var size: String? {
        media.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
    }

    private var icon: String {
        switch media.kind {
        case .video: "video"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        default: "paperclip"
        }
    }
}

// MARK: - Embeds

struct EmbedBlockView: View {
    let media: MediaBlock
    @Environment(\.openURL) private var openURL
    @Environment(\.selectBlock) private var selectBlock

    private var url: URL? { media.src.flatMap(ContentLinkRouter.contentURL) }

    /// `nil` for an iframe without a host: then it is just "Embed". A Google file is named by its link, as Docmost 0.98's
    /// web names it (Docs, Sheets, Slides or Drive).
    private var providerName: String? {
        let provider = media.provider ?? (media.kind == .youtube ? "youtube" : "")
        switch provider {
        case "youtube": return "YouTube"
        case "gdrive", "gsheets": return url.flatMap(EmbedProvider.googleKind)?.name ?? (provider == "gdrive" ? "Google Drive" : "Google Sheets")
        case "iframe", "": return url?.host()
        default: return provider.capitalized
        }
    }

    var body: some View {
        let card = PlaceholderCard(icon: media.kind == .youtube || media.provider == "youtube" ? "play.rectangle" : "rectangle.on.rectangle",
                                   title: providerName ?? String(localized: "Embed"), detail: url?.absoluteString, detailLineLimit: 1) {
            Image(systemName: "arrow.up.right.square").foregroundStyle(.secondary)
        }
        // While editing, a tap selects it, as on the web, and its menu opens it, copies or changes its link; a double tap
        // opens it.
        if let selectBlock {
            card
                .selectsBlock(selectBlock, hint: Text("Shows the embed's actions"), open: Text("Open"), open)
                .accessibilityLabel(providerName ?? String(localized: "Embed"))
        } else {
            Button(action: open) { card }
                .buttonStyle(.plain)
                .disabled(url == nil)
                .accessibilityLabel(providerName.map { Text("\($0) embed, opens in browser") } ?? Text("Embed, opens in browser"))
        }
    }

    private func open() {
        if let url { openURL(url) }
    }
}

// MARK: - Subpages, synced blocks

/// The page's child pages under the heading "Subpages" with their number, sorted as the block says (Docmost 0.97:
/// manual, A–Z, recent); pages with children open in place, as on the web. With `sort` (editing on Docmost 0.97), a
/// menu changes the order once there are two pages or more.
struct SubpagesBlockView: View {
    var sortBy: SubpagesSort = .manual
    /// The block's own heading (Docmost 0.98.1); empty: "Subpages".
    var heading = ""
    /// Docmost 0.98.1's `hideHeading`: no heading and no count, the sort menu stays.
    var hidesHeading = false
    var sort: ((SubpagesSort) -> Void)?
    @Environment(\.renderContext) private var context
    /// While editing, a tap beside the pages and the sort menu selects the list, as on the web, and its menu shows
    /// (`BlockMenu`); VoiceOver gets there from the heading, or from the pages without one.
    @Environment(\.selectBlock) private var selectBlock
    @Environment(\.blockValues) private var kept
    @State private var own = RemoteValue<[SidebarPage]>()

    private var subpages: RemoteValue<[SidebarPage]> { kept?.value(for: context.pageId) ?? own }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Hidden, the heading's row stays only for the sort menu.
            let showsHeader = !hidesHeading || (sort != nil && (subpages.value?.count ?? 0) > 1)
            if showsHeader {
                header(count: subpages.value?.count)
            }
            Group {
            switch subpages.state {
            case .idle, .loading:
                ProgressView().frame(maxWidth: .infinity, minHeight: 40)
            case .failed(let error):
                PlaceholderCard(icon: "doc.on.doc", title: String(localized: "Subpages"), detail: error.userMessage)
            case .loaded(let pages):
                if pages.isEmpty {
                    Text("No subpages.").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(SubpageSorting.sorted(pages, by: sortBy)) { page in
                        SubpageRow(page: page, sortBy: sortBy, depth: 0)
                    }
                }
            }
            }
            .selectableByVoiceOver(hidesHeading ? selectBlock : nil)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.themeBlock, in: RoundedRectangle(cornerRadius: 10))
        .selectsBlockAround(selectBlock)
        .loadsBlock(id: context.pageId) { await load() }
    }

    private func header(count: Int?) -> some View {
        HStack(spacing: 6) {
            if !hidesHeading {
                Text(heading.isEmpty ? String(localized: "Subpages") : heading).font(.subheadline.weight(.semibold))
                    .selectableByVoiceOver(selectBlock)
            }
            if !hidesHeading, let count, count > 0 {
                Text(count, format: .number)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(.themeFill, in: Capsule())
            }
            Spacer(minLength: 0)
            if let sort, let count, count > 1 {
                Menu {
                    Picker("Sort Subpages", selection: Binding { sortBy } set: { sort($0) }) {
                        ForEach(SubpagesSort.allCases, id: \.self) { order in
                            Text(order.title).tag(order)
                        }
                    }
                } label: {
                    Label(sortBy.title, systemImage: "arrow.up.arrow.down")
                        .font(.subheadline)
                }
                .accessibilityIdentifier("subpages-sort")
            }
        }
    }

    private func load() async {
        // Without a page (a template's preview) there are none, as on the web; the spinner would never end.
        guard let pageId = context.pageId else { subpages.show([]); return }
        guard context.canRequest else { return }
        await subpages.load { try await Paginated.all { try await context.send(Endpoints.Pages.children(of: pageId, cursor: $0)) } }
    }
}

/// One child page: opens it; with children of its own, a chevron shows them below, loaded when opened.
private struct SubpageRow: View {
    let page: SidebarPage
    let sortBy: SubpagesSort
    let depth: Int
    @Environment(\.renderContext) private var context
    @Environment(ReaderNavigation.self) private var navigation
    @State private var isExpanded = false
    @State private var children = RemoteValue<[SidebarPage]>()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if page.mayHaveChildren {
                    Button {
                        withAnimation(.snappy) { isExpanded.toggle() }
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isExpanded ? Text("Collapse \(page.displayTitle)") : Text("Expand \(page.displayTitle)"))
                } else {
                    Color.clear.frame(width: 20, height: 24)
                }
                Button {
                    navigation.open(PageSelection(page: page))
                } label: {
                    HStack(spacing: 8) {
                        PageIconView(icon: page.icon, size: 18)
                        Text(page.displayTitle).foregroundStyle(Color.accentColor)
                        Spacer(minLength: 0)
                        if let updated = page.updatedAt {
                            Text(updated, format: .relative(presentation: .numeric, unitsStyle: .abbreviated))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.leading, CGFloat(depth) * 20)
            if isExpanded {
                switch children.state {
                case .loaded(let pages):
                    ForEach(SubpageSorting.sorted(pages, by: sortBy)) { child in
                        SubpageRow(page: child, sortBy: sortBy, depth: depth + 1)
                    }
                case .failed(let error):
                    Text(error.userMessage).font(.caption).foregroundStyle(.secondary).padding(.leading, CGFloat(depth + 1) * 20 + 26)
                default:
                    ProgressView().controlSize(.small).padding(.leading, CGFloat(depth + 1) * 20 + 26)
                }
            }
        }
        .task(id: isExpanded) {
            guard isExpanded, children.value == nil, context.canRequest else { return }
            await children.load { try await Paginated.all { try await context.send(Endpoints.Pages.children(of: page.id, cursor: $0)) } }
        }
    }
}

/// The web's orders for sub-pages.
enum SubpageSorting {
    static func sorted(_ pages: [SidebarPage], by sortBy: SubpagesSort) -> [SidebarPage] {
        switch sortBy {
        case .manual:
            pages
        case .titleAscending:
            pages.sorted { $0.displayTitle.localizedStandardCompare($1.displayTitle) == .orderedAscending }
        case .recent:
            pages.sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
        }
    }
}

struct TransclusionReferenceView: View {
    let sourcePageId: String?
    let transclusionId: String?
    /// Incrementing reloads the content ("Refresh").
    var refreshToken = 0
    var showsIcon = true
    @Environment(\.renderContext) private var context
    @Environment(\.syncedBlockChain) private var chain
    @Environment(\.blockValues) private var kept
    @State private var own = RemoteValue<Answer>()

    /// Refused (the source is gone, or no longer to be read) is an answer, too: as a failed load, it would leave the text
    /// that showed before.
    enum Answer: Sendable {
        case content(ContentDocument)
        case refused(APIError)
    }

    private var answer: RemoteValue<Answer> { kept?.value(for: reference) ?? own }
    private var reference: String { Self.reference(sourcePageId, transclusionId) }
    static func reference(_ sourcePageId: String?, _ transclusionId: String?) -> String { "\(sourcePageId ?? "")/\(transclusionId ?? "")" }
    /// Inside itself (directly or through others; also when made by mistake): shown once, not again inside.
    private var repeats: Bool { chain.contains(reference) }
    /// Inside two others. Each source counts its levels from 0 again (`ContentParser.maxDepth`), so more of them nest
    /// deeper than the stack holds.
    private var isTooDeep: Bool { chain.count >= 2 }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showsIcon {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
                    .accessibilityLabel("Synced block")
            }
            if repeats {
                Text("This synced block contains itself.").font(.subheadline).foregroundStyle(.secondary)
            } else if isTooDeep {
                TooDeepView()
            } else {
                content
            }
        }
        .loadsBlock(id: "\(reference)/\(refreshToken)") {
            guard !repeats, !isTooDeep else { return }
            await load()
        }
    }

    @ViewBuilder private var content: some View {
        switch answer.state {
        case .idle, .loading:
            ProgressView().frame(maxWidth: .infinity, minHeight: 32)
        case .failed(let error):
            Text(error.userMessage).font(.subheadline).foregroundStyle(.secondary)
        case .loaded(.refused(let error)):
            Text(error.userMessage).font(.subheadline).foregroundStyle(.secondary)
        case .loaded(.content(let document)):
            if document.isEmpty {
                Text("Synced block is empty.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                BlockStack(blocks: document.blocks)
                    .environment(\.listDepth, 0)
                    .environment(\.syncedBlockChain, chain + [reference])
            }
        }
    }

    private func load() async {
        guard context.canRequest, let sourcePageId, let transclusionId else {
            answer.show(.refused(.notFound(message: String(localized: "Synced block reference is incomplete."))))
            return
        }
        // Another reference landing here (blocks shifted by an edit) shows the spinner, not old content.
        await answer.load(for: reference) {
            let lookup = try await context.send(Endpoints.Transclusions.lookup([.init(sourcePageId: sourcePageId, transclusionId: transclusionId)]))
            guard let item = lookup.items.first else { return .content(.empty) }
            return switch item.status {
            case "not_found": .refused(.notFound(message: String(localized: "The synced block source no longer exists.")))
            case "no_access": .refused(.forbidden(message: String(localized: "You don't have access to the synced block source.")))
            default: .content(ContentDocument(json: item.content))
            }
        }
    }
}

extension MediaBlock.Kind {
    /// Placeholder title of a file without a name.
    var title: String {
        switch self {
        case .drawio: String(localized: "Draw.io diagram")
        case .excalidraw: String(localized: "Excalidraw drawing")
        case .video: String(localized: "Video")
        case .audio: String(localized: "Audio")
        case .pdf: "PDF"
        case .attachment: String(localized: "File attachment")
        case .embed, .youtube: String(localized: "Embed")
        }
    }
}
