import SwiftUI
import DocmostKit

/// Selects the block a view shows, as a tap does in the web's editor: its menu shows. Nil where blocks aren't edited.
struct SelectBlockAction {
    let select: () -> Void

    func callAsFunction() { select() }
}

extension EnvironmentValues {
    @Entry var selectBlock: SelectBlockAction?
    /// Whether the block a view shows is selected: a selected video's player takes the taps (`VideoBlockView`).
    @Entry var isSelectedBlock = false
    /// The space between a block and the blocks around it: the page's, or its container's (`NodeListView`).
    @Entry var blockSpacing = DocumentBody.spacing
}

extension View {
    /// VoiceOver's way to the menu of a media block that shows a stand-in, whose own action loads it: without it, one
    /// that didn't load couldn't be deleted, as the "…" is gone. Nothing where blocks aren't edited.
    func selectableByVoiceOver(_ select: SelectBlockAction?) -> some View {
        accessibilityActions {
            if let select { Button("Block actions") { select() } }
        }
    }

    /// A card that a tap selects while editing, as the web selects the block, and its menu shows (`BlockMenu`); a double
    /// tap does what a tap does while reading (`open`, named `openTitle` for VoiceOver, whose activation selects).
    func selectsBlock(_ select: SelectBlockAction, hint: Text, open openTitle: Text, _ open: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(count: 2, perform: open)
            .simultaneousGesture(TapGesture().onEnded { select() })
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(hint)
            .accessibilityAction { select() }
            .accessibilityAction(named: openTitle, open)
    }

    /// A thin block with nothing to open, a divider or a page break, that a tap selects while editing (`BlockMenu`):
    /// the tap reaches `reach` points beyond it, into the space up to the blocks around it, which keep their own taps.
    func selectsBlock(_ select: SelectBlockAction, hint: Text, reach: CGFloat) -> some View {
        contentShape(Rectangle().inset(by: -reach))
            .onTapGesture { select() }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(hint)
            .accessibilityAction { select() }
    }

    /// A block with buttons of its own, a page list with its pages: while editing, a tap beside them selects it
    /// (`BlockMenu`), and one on them does what it does while reading. Nothing where blocks aren't edited.
    func selectsBlockAround(_ select: SelectBlockAction?) -> some View {
        contentShape(Rectangle())
            .gesture(TapGesture().onEnded { select?() }, including: select == nil ? .subviews : .all)
    }
}

/// Image from page content: reserves space from its attributes, loads via `MediaLoader`.
struct ContentImageView: View {
    let image: ImageBlock
    @Environment(\.renderContext) private var context
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @Environment(\.openMedia) private var openMedia
    @Environment(\.selectBlock) private var selectBlock
    @State private var loaded: UIImage?
    @State private var standIn = MediaStandIn.loading
    @State private var gate = MediaGate()
    @State private var availableWidth: CGFloat = 0

    private var url: URL? { context.mediaURL(image.src) }

    /// The image's link, read and opened as a text link's.
    private var link: URL? {
        image.href.flatMap { ContentLinkRouter.url(for: $0, baseURL: context.baseURL) }
    }

    var body: some View {
        HStack {
            if image.align == .center || image.align == .right { Spacer(minLength: 0) }
            // At most, not exactly: the width measured below would otherwise be the image's own, and a column that
            // gets narrower (a rotation, a smaller window) would leave the image wider than it.
            content
                .frame(maxWidth: targetWidth)
                .selectableByVoiceOver(loaded == nil ? selectBlock : nil)
            if image.align == .center || image.align == .left { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { availableWidth = $0 }
        .task(id: TaskKey(url: url, width: targetWidth, gate: gate)) { await load() }
        // While editing, a tap selects the image, also one that didn't load (its tap still loads it): its menu replaces
        // or deletes it. Beside a narrow image the tap goes to the page.
        .simultaneousGesture(TapGesture().onEnded { selectBlock?() }, including: selectBlock == nil ? .subviews : .all)
    }

    @ViewBuilder
    private var content: some View {
        if let loaded {
            let shown = ResizableImage(image: loaded)
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(image.alt ?? String(localized: "Image"))
            let media = ViewerMedia(src: image.src, title: image.alt, isDiagram: false)
            if let selectBlock {
                // While editing, a tap selects it (`body`) and a double tap shows it full screen, as the web's editor
                // has it, also for a linked image: its menu opens the link.
                shown
                    .onTapGesture(count: 2) { if let media { openMedia?(media) } }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(Text("Shows the image's actions"))
                    .accessibilityAction { selectBlock() }
                    .accessibilityAction(named: Text("Enlarge")) { if let media { openMedia?(media) } }
            } else if let link {
                // A linked image (Docmost 0.98.1) opens its link, as on the web, where it doesn't enlarge either.
                Button { openURL(link) } label: { shown }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(.isLink)
                    .accessibilityIdentifier("linked-image")
            } else {
                shown.opensFullScreen(media)
            }
        } else {
            switch standIn {
            case .loading:
                placeholder { ProgressView() }
            case .failed(let reason):
                Button { gate.attempt += 1 } label: {
                    placeholder {
                        // As much as the image's place has room for: a small one (an icon, a narrow column) has
                        // none for three lines.
                        ViewThatFits {
                            VStack(spacing: 4) {
                                Label("Image unavailable", systemImage: "photo.badge.exclamationmark")
                                if let reason { Text(reason) }
                                Text("Tap to try again.")
                            }
                            .multilineTextAlignment(.center)
                            .padding(8)
                            Label("Image unavailable", systemImage: "photo.badge.exclamationmark").padding(4)
                            Image(systemName: "photo.badge.exclamationmark")
                        }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                // All of it for VoiceOver, whatever fits.
                .accessibilityLabel(MediaStandIn.failureDetail(String(localized: "Image unavailable"), reason: reason))
                .accessibilityHint(Text("Loads it again"))
            case .otherServer, .large:
                MediaStandInCard(standIn: standIn, icon: "photo", title: image.alt ?? String(localized: "Image"),
                                 failure: String(localized: "Image unavailable"), gate: $gate)
            }
        }
    }

    private func placeholder(@ViewBuilder _ label: () -> some View) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(Color(.secondarySystemFill))
            .aspectRatio(image.aspectRatio ?? 16 / 9, contentMode: .fit)
            .overlay { label() }
    }

    private var targetWidth: CGFloat? { MediaPlacement.width(image.width, in: availableWidth) }

    private struct TaskKey: Equatable {
        let url: URL?
        let width: CGFloat?
        let gate: MediaGate
    }

    private func load() async {
        guard let url, let loader = context.mediaLoader else { return }
        if let waits = gate.standIn(before: url, in: context) { return standIn = waits }
        if gate.stillWaits(standIn) { return }
        guard let width = targetWidth else { return }
        // Not for another width of an image that is there.
        let isUnreadable = loaded == nil && gate.retriesUnreadable(standIn)
        // Another width (a rotation) keeps the image it has until the new one is there.
        if loaded == nil { standIn = .loading }
        do {
            if isUnreadable { await loader.forget(url) }
            let image = try await loader.image(for: url, targetWidth: width, scale: displayScale, maxBytes: gate.maxBytes)
            // Cancelled meanwhile (another width, a tap): the decode of a file already on the device runs to its end
            // all the same, and the newer load may have shown its picture already, from memory.
            guard !Task.isCancelled else { return }
            loaded = image
        } catch {
            guard let failed = MediaGate.standIn(after: error) else { return }
            standIn = failed
            // Logs can be exported, and an image's URL is page content: the client's own line has the server's folder.
            AppLog.ui.debug("Image failed: \(url.deletingLastPathComponent().path, privacy: .private) – \(error.userMessage, privacy: .public)")
        }
    }
}

/// A decoded image drawn as `Image(uiImage:).resizable()` draws it, at the size it is given, but an animated one (a
/// GIF's frames, `MediaLoader.decode`) plays: SwiftUI's `Image` shows its first frame only. With Accessibility ›
/// Motion › Animated Images off, it shows that frame too.
struct ResizableImage: View {
    let image: UIImage
    @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages

    var body: some View {
        if playsAnimatedImages, image.images != nil {
            PlayingImage(image: image)
        } else {
            Image(uiImage: image.images?.first ?? image).resizable()
        }
    }
}

/// UIImageView plays an animated image by itself (`AnimatedImageView`).
private struct PlayingImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> AnimatedImageView {
        let view = AnimatedImageView()
        view.isAccessibilityElement = true
        view.accessibilityTraits = .image
        return view
    }

    func updateUIView(_ view: AnimatedImageView, context: Context) {
        view.show(image)
    }

    /// Any size, as a resizable `Image`: the frame and aspect ratio around it decide, its own size where none is given.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AnimatedImageView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: image.size)
    }
}

/// Plays an animated image as often as its file says (`UIImage.plays`), then stays on its last frame, as the web's
/// `<img>` does: set as its `image`, UIImageView plays one on and on.
final class AnimatedImageView: UIImageView {
    /// The image it was given, which isn't `image` while it plays the frames.
    private var shown: UIImage?

    func show(_ shown: UIImage) {
        guard shown !== self.shown else { return }
        self.shown = shown
        stopAnimating()
        if let frames = shown.images, let plays = shown.plays {
            animationImages = frames
            animationDuration = shown.duration
            animationRepeatCount = plays
            image = frames.last
            startAnimating()
        } else {
            animationImages = nil
            image = shown
        }
    }
}
