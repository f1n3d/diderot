import SwiftUI
import DocmostKit

/// Files or a folder in SharePoint, OneDrive, Box or Dropbox, as a card of links: the web frames the service's preview,
/// which needs the user's sign-in there; here each opens in the browser. While editing a tap selects the card, as on the
/// web, and its menu shows (`BlockMenu`), and a double tap on one opens it.
struct CloudItemsView: View {
    let service: CloudItem.Service
    let items: [CloudItem]
    let isFolder: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(isFolder ? service.folderTitle : service.title, systemImage: isFolder ? "folder" : "doc")
                .font(.caption)
                .foregroundStyle(.secondary)
            if items.isEmpty {
                Text("No files").foregroundStyle(.secondary).selectableByVoiceOver(selectBlock)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let row = Label(item.title.isEmpty ? String(localized: "Untitled") : item.title,
                                systemImage: isFolder ? "folder.fill" : "doc.text")
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                if let selectBlock {
                    row.selectsBlock(selectBlock, hint: Text("Shows the block's actions"), open: Text("Open")) { open(item) }
                } else {
                    Button { open(item) } label: { row }
                        .buttonStyle(.plain)
                        .disabled(item.webURL == nil)
                }
            }
        }
        .padding(12)
        .background(.themeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .selectsBlockAround(selectBlock)
        .accessibilityIdentifier("\(service.rawValue)-\(isFolder ? "folder" : "files")")
    }

    private func open(_ item: CloudItem) {
        if let url = item.webURL.flatMap({ ContentLinkRouter.contentURL($0.absoluteString) }) { openURL(url) }
    }
}

extension CloudItem.Service {
    var title: LocalizedStringKey {
        switch self {
        case .microsoft: "SharePoint"
        case .box: "Box"
        case .dropbox: "Dropbox"
        }
    }

    var folderTitle: LocalizedStringKey {
        switch self {
        case .microsoft: "SharePoint Folder"
        case .box: "Box Folder"
        case .dropbox: "Dropbox Folder"
        }
    }
}

/// HTML that the server keeps and the web shows in a frame (Docmost 0.99): a card here, as the app runs no code from pages.
struct HTMLBlockView: View {
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        let card = PlaceholderCard(icon: "chevron.left.forwardslash.chevron.right", title: String(localized: "HTML Block"),
                                   detail: String(localized: "Shows in the web editor."))
        if let selectBlock {
            card.selectsBlock(selectBlock, hint: Text("Shows the block's actions"), reach: 0).accessibilityIdentifier("html-block")
        } else {
            card.accessibilityIdentifier("html-block")
        }
    }
}
