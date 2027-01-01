import SwiftUI
import UIKit
import UniformTypeIdentifiers
import ObjectiveC
import DocmostKit

/// Synced blocks on the clipboard in the web editor's format: copying writes
/// `<div data-type="transclusionReference" data-source-page-id="…" data-transclusion-id="…"></div>` as HTML (so the
/// web client can paste it too), plus a custom type the app detects without reading the clipboard. Plain text holds
/// readable content, not the HTML the web client puts there: the keyboard offers it as a paste suggestion.
nonisolated enum SyncedBlockClipboard {
    struct Reference: Codable, Equatable, Sendable {
        let sourcePageId: String
        let transclusionId: String
    }

    static let appType = "io.github.f1n3d.diderot.synced-block"

    static func html(for reference: Reference) -> String {
        "<div data-type=\"transclusionReference\" data-source-page-id=\"\(reference.sourcePageId)\" data-transclusion-id=\"\(reference.transclusionId)\"></div>"
    }

    @MainActor static func copy(_ reference: Reference, text: String?) {
        let html = html(for: reference)
        let plain = text?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? String(localized: "Synced block")
        var item: [String: Any] = [UTType.html.identifier: html, UTType.utf8PlainText.identifier: plain]
        if let data = try? JSONEncoder().encode(reference) { item[appType] = data }
        UIPasteboard.general.setItems([item])
    }

    /// Whether a block copied in the app is available (checkable without reading the clipboard).
    @MainActor static var hasAppContent: Bool { UIPasteboard.general.contains(pasteboardTypes: [appType]) }

    /// Block copied in the app (the paste-synced-block command is offered only when `hasAppContent` is true).
    @MainActor static func read() -> Reference? {
        UIPasteboard.general.data(forPasteboardType: appType)
            .flatMap { try? JSONDecoder().decode(Reference.self, from: $0) }
    }

    /// Extracts the reference from the web editor's HTML or text.
    static func parse(_ text: String) -> Reference? {
        guard text.contains("transclusionReference") else { return nil }
        func attribute(_ name: String) -> String? {
            guard let range = text.range(of: "\(name)=\"") else { return nil }
            let rest = text[range.upperBound...]
            guard let end = rest.firstIndex(of: "\"") else { return nil }
            let value = String(rest[..<end])
            return value.isEmpty ? nil : value
        }
        guard let source = attribute("data-source-page-id"), let id = attribute("data-transclusion-id") else { return nil }
        return Reference(sourcePageId: source, transclusionId: id)
    }
}

/// "Paste" in the active editor as in the web client: a copied synced block is embedded, a pasted web link may become an
/// integration card or mention or an embedded database (`DocumentModel.pasteLink`), and a picture is uploaded. SwiftUI
/// has no hook, so this proxy becomes `pasteDelegate` of the `TextEditor`'s UIKit text view and forwards the rest to the
/// previous delegate.
final class EditorPasteProxy: NSObject, UITextPasteDelegate {
    // Also read by `responds(to:)`/`forwardingTarget(for:)`, which UIKit calls nonisolated, always on the main thread.
    private nonisolated weak let previous: (any UITextPasteDelegate)?
    private let onReference: @MainActor (SyncedBlockClipboard.Reference) -> Void
    private let onLink: @MainActor (String) -> Bool
    private let onBlocks: @MainActor (BlockClipboard.Copied) -> Bool
    private let onPictures: @MainActor (Pictures) -> Void
    /// The pictures of a paste as they load, once it is known which of its items are ones.
    typealias Pictures = Task<[Task<(Data, UTType), any Error>], Never>
    /// The items of the paste under way that come with a picture: the text view hands its items over one by one.
    private var withPicture: [PasteContext] = []
    private static var key: UInt8 = 0

    private init(previous: (any UITextPasteDelegate)?, onReference: @escaping @MainActor (SyncedBlockClipboard.Reference) -> Void,
                 onLink: @escaping @MainActor (String) -> Bool, onBlocks: @escaping @MainActor (BlockClipboard.Copied) -> Bool,
                 onPictures: @escaping @MainActor (Pictures) -> Void) {
        self.previous = previous
        self.onReference = onReference
        self.onLink = onLink
        self.onBlocks = onBlocks
        self.onPictures = onPictures
    }

    /// Attaches the proxy to the currently focused text view (once per view). `onLink` gets a pasted web link and
    /// returns true if it inserts something itself (Docmost 0.97: integration links, database links); `onBlocks` gets
    /// blocks copied in the app, and returns false where their text goes in instead; `onPictures` all pictures of a paste,
    /// at once: whether an item is one can take a while to tell, and another line may be edited by then.
    @MainActor static func install(onReference: @escaping @MainActor (SyncedBlockClipboard.Reference) -> Void,
                                   onLink: @escaping @MainActor (String) -> Bool,
                                   onBlocks: @escaping @MainActor (BlockClipboard.Copied) -> Bool,
                                   onPictures: @escaping @MainActor (Pictures) -> Void) {
        guard let textView = FirstResponder.current as? UITextView else { return }
        if let proxy = objc_getAssociatedObject(textView, &key) as? EditorPasteProxy, textView.pasteDelegate === proxy {
            return
        }
        // A page can't hold Genmoji and stickers: the editor showed them, and only an invisible character was saved.
        textView.supportsAdaptiveImageGlyph = false
        let proxy = EditorPasteProxy(previous: textView.pasteDelegate, onReference: onReference, onLink: onLink, onBlocks: onBlocks,
                                     onPictures: onPictures)
        // `pasteDelegate` is weak; the text view retains the proxy itself.
        objc_setAssociatedObject(textView, &key, proxy, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        textView.pasteDelegate = proxy
    }

    // The previous delegate handles everything except transforming the pasted items.
    nonisolated override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || (previous?.responds(to: selector) ?? false)
    }

    nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
        previous?.responds(to: selector) == true ? previous : nil
    }

    /// The pasted items as the text view joins them, with a space between, but without the pictures in rich text: each left
    /// an invisible character. Taken out here, the character stays where code holds it itself.
    func textPasteConfigurationSupporting(_ supporting: any UITextPasteConfigurationSupporting,
                                          combineItemAttributedStrings items: [NSAttributedString], for range: UITextRange) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, item) in items.enumerated() {
            if index > 0 { text.append(NSAttributedString(string: " ")) }
            item.enumerateAttributes(in: NSRange(location: 0, length: item.length)) { attributes, range, _ in
                if attributes[.attachment] == nil, attributes[.adaptiveImageGlyph] == nil { text.append(item.attributedSubstring(from: range)) }
            }
        }
        return text
    }

    func textPasteConfigurationSupporting(_ supporting: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
        let context = PasteContext(item: item, supporting: supporting, previous: previous, onReference: onReference, onLink: onLink, onBlocks: onBlocks)
        guard UploadFile.pictureType(of: item.itemProvider) != nil else { return pasteText(context) }
        withPicture.append(context)
        guard withPicture.count == 1 else { return }
        onPictures(Task {
            let items = withPicture
            withPicture = []
            var pictures: [Task<(Data, UTType), any Error>] = []
            for context in items {
                let provider = context.item.itemProvider
                guard await UploadFile.isPicture(provider) else { pasteText(context); continue }
                // The text view would make an invisible character of it.
                context.item.setNoResult()
                pictures.append(Task { try await UploadFile.picture(provider) })
            }
            return pictures
        })
    }

    /// Anything but a picture: copied blocks, a link or text.
    private func pasteText(_ context: PasteContext) {
        let provider = context.item.itemProvider
        // Loading calls back on a background thread; finishing runs on the main thread.
        let finish: @Sendable (SyncedBlockClipboard.Reference?, String?) -> Void = { reference, link in
            Task { @MainActor in context.finish(with: reference, link: link) }
        }
        if provider.hasItemConformingToTypeIdentifier(BlockClipboard.appType) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: BlockClipboard.appType) { data, _ in
                let blocks = data.flatMap { try? JSONDecoder().decode(BlockClipboard.Copied.self, from: $0) }
                Task { @MainActor in context.finish(with: nil, link: nil, blocks: blocks) }
            }
        } else if provider.hasItemConformingToTypeIdentifier(SyncedBlockClipboard.appType) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: SyncedBlockClipboard.appType) { data, _ in
                finish(data.flatMap { try? JSONDecoder().decode(SyncedBlockClipboard.Reference.self, from: $0) }, nil)
            }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier), !provider.hasItemConformingToTypeIdentifier(UTType.html.identifier) {
            // A copied link (Safari, the share sheet): maybe an integration's or a database's. Loaded as a URL: the
            // type's data is an archived NSURL, not the address.
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                finish(nil, url?.absoluteString)
            }
        } else if let type = [UTType.html, UTType.utf8PlainText, UTType.plainText].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                let text = data.flatMap { String(data: $0, encoding: .utf8) }
                finish(text.flatMap(SyncedBlockClipboard.parse), type == .html ? nil : text)
            }
        } else {
            context.finish(with: nil, link: nil)
        }
    }
}

/// One in-flight paste: either as a synced block or unchanged via the previous delegate.
private final class PasteContext {
    let item: any UITextPasteItem
    private let supporting: any UITextPasteConfigurationSupporting
    private weak var previous: (any UITextPasteDelegate)?
    private let onReference: @MainActor (SyncedBlockClipboard.Reference) -> Void
    private let onLink: @MainActor (String) -> Bool
    private let onBlocks: @MainActor (BlockClipboard.Copied) -> Bool

    init(item: any UITextPasteItem, supporting: any UITextPasteConfigurationSupporting, previous: (any UITextPasteDelegate)?,
         onReference: @escaping @MainActor (SyncedBlockClipboard.Reference) -> Void, onLink: @escaping @MainActor (String) -> Bool,
         onBlocks: @escaping @MainActor (BlockClipboard.Copied) -> Bool) {
        self.item = item
        self.supporting = supporting
        self.previous = previous
        self.onReference = onReference
        self.onLink = onLink
        self.onBlocks = onBlocks
    }

    func finish(with reference: SyncedBlockClipboard.Reference?, link: String?, blocks: BlockClipboard.Copied? = nil) {
        if let blocks, onBlocks(blocks) {
            item.setNoResult()
        } else if let reference {
            item.setNoResult()
            onReference(reference)
        } else if let link, onLink(link) {
            item.setNoResult()
        } else if let previous, previous.responds(to: #selector(UITextPasteDelegate.textPasteConfigurationSupporting(_:transform:))) {
            previous.textPasteConfigurationSupporting?(supporting, transform: item)
        } else if let text = link, item.itemProvider.registeredContentTypes.allSatisfy({ $0.conforms(to: .plainText) }),
                  let view = supporting as? UITextView, view.selectedRange.length > 0 {
            // Plain text over a selection: the text view gives it all its first letter has, a comment that ends in it too.
            TextInputHooks.setTypingAttributes(for: text, over: view.selectedRange, in: view)
            item.setResult(attributedString: NSAttributedString(string: text, attributes: view.typingAttributes))
        } else {
            item.setDefaultResult()
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
