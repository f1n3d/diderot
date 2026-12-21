import SwiftUI
import DocmostKit

/// Files or a folder in SharePoint or OneDrive (Docmost 0.98's Microsoft 365 blocks), as a card of links: the web frames
/// Microsoft's preview, which needs the user's Microsoft sign-in; here each opens in the browser. While editing a tap
/// selects the card, as on the web, and its menu shows (`BlockMenu`), and a double tap on one opens it.
struct MicrosoftItemsView: View {
    let items: [MicrosoftItem]
    let isFolder: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(isFolder ? "SharePoint Folder" : "SharePoint", systemImage: isFolder ? "folder" : "doc")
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
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .selectsBlockAround(selectBlock)
        .accessibilityIdentifier(isFolder ? "microsoft-folder" : "microsoft-files")
    }

    private func open(_ item: MicrosoftItem) {
        if let url = item.webURL.flatMap({ ContentLinkRouter.contentURL($0.absoluteString) }) { openURL(url) }
    }
}
