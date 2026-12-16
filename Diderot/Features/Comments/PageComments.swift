import Foundation
import Observation
import DocmostKit

/// A page's comments, shared by the toolbar button (count) and the sheet. A change shows its answer at once and reloads the
/// list in the background: the server supplies names and timestamps.
@MainActor
@Observable
final class PageComments {
    let pageId: String
    /// Up to five loads run at once (the badge, each sheet open, refresh, the focus lookup, each change), and only the
    /// latest one's answer counts. A slow earlier one hid a comment just posted, or brought back a deleted one.
    private let list = RemoteValue<[PageComment]>()
    private unowned let session: AppSession

    var state: LoadState<[PageComment]> { list.state }

    init(pageId: String, session: AppSession) {
        self.pageId = pageId
        self.session = session
    }

    /// Top-level comments (replies hang off them).
    var threads: [PageComment] { (state.value ?? []).filter { !$0.isReply } }
    /// Open comments: the number on the button.
    var openCount: Int { threads.filter { !$0.isResolved }.count }

    func replies(to comment: PageComment) -> [PageComment] {
        (state.value ?? []).filter { $0.parentCommentId == comment.id }
    }

    func comment(id: String) -> PageComment? {
        state.value?.first { $0.id == id }
    }

    enum Composing: Equatable {
        case new
        case reply(PageComment)
        case edit(PageComment)
    }

    /// What the comment sheet's composer writes, and its text: kept here rather than in the sheet, so closing it (Done,
    /// a swipe, a link, Show on Page) doesn't lose a comment being written. Cleared once it is sent.
    var composing = Composing.new
    var draft = ""
    /// The comment or reply being written when an edit began: the composer takes it up again after the edit.
    private var setAside: (composing: Composing, draft: String)?
    /// Why the last send, delete or resolve failed: kept here like the draft, so a sheet closed while sending shows it
    /// when it opens again.
    var error: String?
    /// The draft is going out. Kept here like the draft: in the sheet, one closed while sending opened again with Send
    /// enabled and the same draft, and a tap posted the comment twice.
    private(set) var isSending = false

    /// Writes a reply to `comment`: a comment or reply being written becomes it rather than vanishing.
    func startReply(to comment: PageComment) {
        if case .edit = composing { startOver() }
        composing = .reply(comment)
        error = nil
    }

    /// Edits `comment`, whose text is `text`; a comment or reply being written waits for the edit's end.
    func startEdit(of comment: PageComment, text: String) {
        if case .edit = composing {} else if !draft.isEmpty {
            // One set aside already: the edit it waited for lost its comment and became a new one (`dropGoneTarget`).
            setAside = (composing, [setAside?.draft, draft].compactMap(\.self).joined(separator: "\n\n"))
        }
        composing = .edit(comment)
        draft = text
        error = nil
    }

    /// Drops the reply or edit being written.
    func cancel() {
        startOver()
        error = nil
    }

    /// The composer after a send or Cancel: empty, or with what an edit set aside.
    private func startOver() {
        (composing, draft) = setAside ?? (.new, "")
        setAside = nil
        dropGoneTarget()
    }

    /// What a send wrote, for the sheet to show: a new thread, a reply in a thread, or an edit.
    enum Sent: Equatable {
        case new(thread: String)
        case reply(thread: String)
        case edit
    }

    /// Sends the draft as `composing` says. The composer starts over only if it still holds the text sent: text
    /// written after Send didn't go out, and starting over lost it. `nil` when nothing went out (another send runs,
    /// the draft is empty) or it failed (`error` says why).
    func send() async -> Sent? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return nil }
        let mode = composing
        isSending = true
        defer { isSending = false }
        error = nil
        do {
            let sent: Sent
            switch mode {
            case .new: sent = .new(thread: try await create(text: text, replyTo: nil).id)
            case .reply(let comment):
                try await create(text: text, replyTo: comment)
                sent = .reply(thread: comment.parentCommentId ?? comment.id)
            case .edit(let comment):
                try await update(comment, text: text)
                sent = .edit
            }
            if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                startOver()
            }
            return sent
        } catch {
            self.error = error.userMessage
            return nil
        }
    }

    /// The comment with this ID, loading the list again if it's unknown: a collaborator's new comment whose mark came
    /// through the live document already.
    func comment(id: String, reloadingIfMissing: Bool) async -> PageComment? {
        if let found = comment(id: id) { return found }
        guard reloadingIfMissing else { return nil }
        await load()
        return comment(id: id)
    }

    /// A reply or edit whose comment is gone meanwhile (deleted elsewhere) becomes a new comment, its text kept.
    func dropGoneTarget() {
        switch composing {
        case .reply(let target), .edit(let target):
            if comment(id: target.id) == nil { composing = .new }
        case .new: break
        }
    }

    /// Resolving, as in the web client: free from Docmost 0.98 on, before a licensed feature.
    var canResolve: Bool {
        session.ready.map { Self.canResolve(serverVersion: $0.serverVersion, entitlements: $0.entitlements) } ?? false
    }

    /// Docmost 0.98 resolves without a license and no longer lists the feature; an older server, or one whose version
    /// isn't known, resolves where the license has it.
    static func canResolve(serverVersion: String?, entitlements: Entitlements) -> Bool {
        ReadySession.supportsDocmost098(serverVersion) || entitlements.has("comment:resolution")
    }

    func load() async {
        guard let ready = session.ready else { return }
        await list.load {
            try await Paginated.all { cursor in
                try await session.load(Endpoints.Comments.list(pageId: self.pageId, cursor: cursor), of: ready)
            }
        }
    }

    /// Page comment or reply.
    @discardableResult
    func create(text: String, replyTo: PageComment?) async throws -> PageComment {
        try await add(Endpoints.Comments.create(pageId: pageId, text: text, parentCommentId: replyTo?.id))
    }

    /// Inline comment on a passage; the editor then marks it with the returned ID.
    func createInline(text: String, selection: String) async throws -> PageComment {
        try await add(Endpoints.Comments.createInline(pageId: pageId, text: text, selection: selection))
    }

    func update(_ comment: PageComment, text: String) async throws {
        try await replace(Endpoints.Comments.update(commentId: comment.id, text: text))
    }

    func delete(_ comment: PageComment) async throws {
        _ = try await session.send(Endpoints.Comments.delete(commentId: comment.id))
        changed { $0.removeAll { $0.id == comment.id || $0.parentCommentId == comment.id } }
    }

    func setResolved(_ comment: PageComment, _ resolved: Bool) async throws {
        try await replace(Endpoints.Comments.resolve(commentId: comment.id, pageId: pageId, resolved: resolved))
    }

    private func add(_ endpoint: Endpoint<PageComment>) async throws -> PageComment {
        let me = session.ready?.currentUser.user
        let created = try await session.send(endpoint).withCreator(me.map { UserRef(id: $0.id, name: $0.name, avatarUrl: $0.avatarUrl) })
        changed { $0.append(created) }
        return created
    }

    private func replace(_ endpoint: Endpoint<PageComment>) async throws {
        let changedComment = try await session.send(endpoint)
        changed { comments in
            guard let index = comments.firstIndex(where: { $0.id == changedComment.id }) else { return }
            comments[index] = changedComment.withCreator(comments[index].creator)
        }
    }

    /// Shows a change at once, and reloads the list in the background for what only the server knows. Each change used
    /// to wait for the whole list, and an inline comment's mark with it.
    private func changed(_ change: (inout [PageComment]) -> Void) {
        // A load started before the change doesn't overwrite it (`RemoteValue.show`); the next one starts right away.
        if var comments = list.value {
            change(&comments)
            list.show(comments)
        }
        Task { await load() }
    }
}
