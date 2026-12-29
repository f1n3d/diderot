import SwiftUI
import DocmostKit

// MARK: - Link cards (Docmost 0.98.1)

/// A web page's preview as the server read it when the link was added: title, two lines of description and the address,
/// with the page's icon and image on the right, as the web's card shows them. Without a title only the address. The icon
/// and image load by themselves only where content from other servers does (`RemoteThumbnail`); otherwise a globe and
/// no image. A tap opens the address; while editing it selects the card, as on the web, and its menu shows
/// (`BlockMenu`), and a double tap opens it.
struct LinkCardView: View {
    let preview: WebPagePreview
    @Environment(\.renderContext) private var context
    @Environment(\.openURL) private var openURL
    @Environment(\.selectBlock) private var selectBlock

    /// Only a web address, as the web's card links only those.
    static func webURL(_ link: String) -> URL? {
        ContentLinkRouter.contentURL(link).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
    }

    private var url: URL? { Self.webURL(preview.url) }

    var body: some View {
        Group {
            if let selectBlock {
                card.selectsBlock(selectBlock, hint: Text("Shows the card's actions"), open: Text("Open Link"), open)
            } else {
                Button(action: open) { card }
                    .buttonStyle(.plain)
                    .disabled(url == nil)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isLink)
            }
        }
        .accessibilityIdentifier("link-card")
    }

    private func open() {
        if let url { openURL(url) }
    }

    private var card: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                if let title = preview.title {
                    Text(title).font(.headline).lineLimit(1)
                    if let description = preview.description {
                        Text(description).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                HStack(spacing: 6) {
                    RemoteThumbnail(url: preview.title == nil ? nil : preview.icon, server: context.baseURL, size: 14,
                                    shape: RoundedRectangle(cornerRadius: 3)) {
                        Image(systemName: "globe").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(preview.location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let image = preview.image, context.loadsByItself(image) {
                RemoteThumbnail(url: image, server: context.baseURL, size: 64, shape: RoundedRectangle(cornerRadius: 8)) {
                    RoundedRectangle(cornerRadius: 8).fill(Color(.tertiarySystemFill))
                }
                .accessibilityHidden(true)
            }
        }
        .padding(12)
        .background(.themeBlock, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }
}

// MARK: - Page lists (Docmost 0.98.1)

/// One page of a page list: icon, title, a line below (who changed it, its space, its labels) and when, as the web's
/// rows; a tap opens it.
private struct PageListRow: View {
    let pageId: String
    let title: String
    let icon: String?
    let isBase: Bool
    let detail: String?
    let labels: [String]
    let date: Date?
    @Environment(ReaderNavigation.self) private var navigation

    var body: some View {
        Button {
            navigation.open(PageSelection(pageId: pageId, title: title))
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                PageIconView(icon: icon, size: 18, isBase: isBase)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(2)
                    if let detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if !labels.isEmpty {
                        Text(labels.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if let date {
                    Text(date, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The frame of a page list: its heading, then a spinner, the rows, a message or the error with "Try Again". While
/// editing, a tap beside the rows selects the list, as on the web, and its menu shows (`BlockMenu`); VoiceOver gets there
/// from the heading, or from the rows without one.
private struct PageListFrame<Item: Sendable, Rows: View>: View {
    let heading: String?
    let state: LoadState<[Item]>
    let message: String?
    let retry: () -> Void
    @ViewBuilder let rows: ([Item]) -> Rows
    @Environment(\.selectBlock) private var selectBlock

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let heading {
                Text(heading).font(.subheadline.weight(.semibold)).selectableByVoiceOver(selectBlock)
            }
            Group {
            if let message {
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            } else {
                switch state {
                case .idle, .loading:
                    ProgressView().frame(maxWidth: .infinity, minHeight: 40)
                case .failed(let error):
                    VStack(alignment: .leading, spacing: 4) {
                        Text(error.userMessage).font(.subheadline).foregroundStyle(.secondary)
                        Button("Try Again", action: retry).font(.subheadline)
                    }
                case .loaded(let items):
                    if items.isEmpty {
                        Text("No matching pages.").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        rows(items)
                    }
                }
            }
            }
            .selectableByVoiceOver(heading == nil ? selectBlock : nil)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.themeBlock, in: RoundedRectangle(cornerRadius: 10))
        .selectsBlockAround(selectBlock)
    }
}

/// The pages changed last, as the block's filter says (`pages/recently-updated`): who changed each and when, and its
/// space once the list holds pages of several.
struct RecentlyUpdatedBlockView: View {
    let query: RecentlyUpdatedQuery
    let hidesHeading: Bool
    @Environment(\.renderContext) private var context
    @Environment(\.pageRefreshes) private var refreshes
    @Environment(\.blockValues) private var kept
    @State private var own = RemoteValue<[RecentlyUpdatedPage]>()
    @State private var attempt = 0

    private var pages: RemoteValue<[RecentlyUpdatedPage]> { kept?.value(for: query) ?? own }

    var body: some View {
        PageListFrame(heading: hidesHeading ? nil : String(localized: "Recently Updated"), state: pages.state, message: message,
                      retry: { attempt += 1 }) { items in
            let spaces = Set(items.compactMap(\.spaceName)).count
            ForEach(items) { page in
                PageListRow(pageId: page.id, title: page.displayTitle, icon: page.icon, isBase: page.isBase ?? false,
                            detail: detail(page, showsSpace: spaces > 1), labels: [], date: page.updatedAt)
            }
        }
        .accessibilityIdentifier("recently-updated")
        .loadsBlock(id: TaskKey(spaceId: context.spaceId, query: query, attempt: attempt, refresh: refreshes)) { await load() }
    }

    /// Without the page's space (a template's preview) the server has nothing to search, as the web says.
    private var message: String? {
        if context.spaceId == nil { return String(localized: "Results appear when this block is used in a space.") }
        if query.scope == .spaces, query.spaceIds.isEmpty { return String(localized: "No matching pages.") }
        return nil
    }

    private func detail(_ page: RecentlyUpdatedPage, showsSpace: Bool) -> String? {
        let space = showsSpace ? page.spaceName : nil
        switch (page.lastEditorName.flatMap { $0.isEmpty ? nil : $0 }, space) {
        case let (name?, space?): return String(localized: "Updated by \(name) · \(space)")
        case let (name?, nil): return String(localized: "Updated by \(name)")
        case let (nil, space?): return space
        case (nil, nil): return nil
        }
    }

    private struct TaskKey: Hashable {
        let spaceId: String?
        let query: RecentlyUpdatedQuery
        let attempt: Int
        let refresh: Int
    }

    private func load() async {
        guard message == nil, let spaceId = context.spaceId, context.canRequest else { return }
        await pages.load { try await context.send(Endpoints.Pages.recentlyUpdated(query, spaceId: spaceId)) }
    }
}

/// Pages with the block's labels (`labels/query-pages`), sorted as it says, with their space and labels where it shows
/// them, and when they were made or changed.
struct PagesByLabelBlockView: View {
    let query: PagesByLabelQuery
    @Environment(\.renderContext) private var context
    @Environment(\.pageRefreshes) private var refreshes
    @Environment(\.blockValues) private var kept
    @State private var own = RemoteValue<[LabeledPage]>()
    @State private var attempt = 0

    private var pages: RemoteValue<[LabeledPage]> {
        // Only what the server answers: a new heading keeps the rows.
        var asked = query
        asked.heading = ""
        asked.showsSpace = false
        return kept?.value(for: asked) ?? own
    }

    var body: some View {
        PageListFrame(heading: query.heading.isEmpty ? String(localized: "Pages by Label") : query.heading, state: pages.state,
                      message: message, retry: { attempt += 1 }) { items in
            ForEach(items) { page in
                PageListRow(pageId: page.id, title: page.displayTitle, icon: page.icon, isBase: page.isBase ?? false,
                            detail: query.showsSpace ? page.space?.name : nil, labels: query.showsLabels ? page.labels ?? [] : [],
                            date: query.sortBy == .createdAt ? page.createdAt : page.updatedAt)
            }
        }
        .accessibilityIdentifier("pages-by-label")
        .loadsBlock(id: TaskKey(pageId: context.pageId, query: query, attempt: attempt, refresh: refreshes)) { await load() }
    }

    private var message: String? {
        if query.labels.isEmpty { return String(localized: "No labels selected.") }
        if query.scope == .current, context.pageId == nil { return String(localized: "Results appear when this block is used in a space.") }
        if query.scope == .spaces, query.spaceIds.isEmpty { return String(localized: "No matching pages.") }
        return nil
    }

    private struct TaskKey: Hashable {
        let pageId: String?
        let query: PagesByLabelQuery
        let attempt: Int
        let refresh: Int
    }

    private func load() async {
        guard message == nil, context.canRequest else { return }
        await pages.load { try await context.send(Endpoints.Labels.queryPages(query, pageId: context.pageId)).items }
    }
}

extension EnvironmentValues {
    /// How often the page was pulled to refresh: the lists the page shows load again with it.
    @Entry var pageRefreshes = 0
}
