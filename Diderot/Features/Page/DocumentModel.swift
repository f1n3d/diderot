import Foundation
import Observation
import SwiftUI
import DocmostKit

/// Page view state: the document (REST snapshot, later the engine's), one active text block as a `TextEditor`, and
/// block operations through the engine. Return/Backspace split or join blocks.
@MainActor
@Observable
final class DocumentModel {
    enum ReadOnlyReason: Equatable {
        case noPermission, trash, offline, notConnected
        /// The server runs this Docmost version, newer than the bundled editor (`ReadySession.newerServerVersion`).
        case newerServer(String)
        /// A verified or approved page: editing takes that back, so the page asks first (`VerifiedPageBanner`).
        case verified(PageVerification.Lock)
        /// The page's verification hasn't come yet; the engine waits for it.
        case checkingVerification
        /// The server didn't say the page's verification since it opened: editing waits for it (`VerificationPausedBanner`).
        case verificationUnavailable
    }

    struct Active: Equatable {
        let ref: NodeRef
        let type: String
        let attrs: [String: JSONValue]?
        /// Path of the enclosing list item (`listItem`/`taskItem`), if any.
        let itemPath: [Int]?
    }

    let page: Page
    /// The page's engine from opening to closing: where it is, why the page is read-only, the unsent changes and uploads.
    let connection: EngineConnection
    var engine: (any DocumentEngine)? { connection.engine }
    private(set) var document: PMNode {
        didSet {
            // Its blocks as they are now, or none where one of its ends went.
            if let range = blockRange, !editsBlockRange { blockRange = range.moved(to: document, from: oldValue) }
        }
    }
    var isLive: Bool { connection.isLive }
    var readOnlyReason: ReadOnlyReason? { connection.readOnlyReason }
    /// The page's one text editor and its input on the way to the engine: the block being edited, its text and
    /// selection, the input not yet saved, and the saves.
    let session: ActiveTextSession
    private(set) var active: Active? {
        get { session.active }
        set { session.active = newValue }
    }
    /// A block is being edited. Changes only when editing starts or ends, so every block can watch it (not `active`).
    var hasActiveBlock: Bool { session.hasActiveBlock }
    /// How often editing started (`ActiveTextSession.editingStarts`).
    var editingStarts: Int { session.editingStarts }
    var activeText: AttributedString {
        get { session.text }
        set { session.text = newValue }
    }
    var activeSelection: AttributedTextSelection {
        get { session.selection }
        set { session.selection = newValue }
    }
    /// Font the active text block draws with (set by its `TextNodeView`); saving compares system bold against it.
    var activeFont: Font {
        get { session.font }
        set { session.font = newValue }
    }
    /// The active code block's text, in `activeText` without formatting (`ActiveTextSession.code`).
    var activeCode: String {
        get { session.code }
        set { session.code = newValue }
    }
    /// Where the caret goes, until the editor has placed it there (`ActiveTextEditor`).
    var cursorRequest: CursorRequest? {
        didSet {
            cursorRequests += 1
            cursorReminder?.cancel()
            guard cursorRequest != nil else { return }
            cursorReminder = Task { [weak self] in
                for _ in 0..<20 {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    self?.cursorRequests += 1
                }
            }
        }
    }
    /// The editor hears of a request by this count. SwiftUI tells it of no second change in the same frame, nor of the
    /// same place asked for again before its next update, as by two quick Returns: the caret stayed hidden, and the keys
    /// waited for it for good (`HeldKeys`). So a request not carried out counts again, for a second at most: an editor
    /// that comes later carries it out as it appears.
    private(set) var cursorRequests = 0
    @ObservationIgnored private var cursorReminder: Task<Void, Never>?
    /// Coordinate space of the scroll content; the active editor is measured in it.
    nonisolated static let documentSpace = "document"
    /// Active editor frame (incl. slash/mention menu) in the document space, to center it above the keyboard;
    /// `.zero` until the new editor is measured.
    var activeBlockFrame: CGRect = .zero
    /// Where the page's one text editor lies (`PageEditor`, document space): over the text of the block that reported
    /// it last. Until the newly active block reports its place, the editor stays hidden at the old one.
    var editorFrame: (ref: NodeRef, frame: CGRect)?
    /// How tall the page's text editor draws the active block's text. The block takes this height for its hidden copy
    /// of the text: the copy breaks lines on its own (it hyphenates long words, the editor doesn't), and its height
    /// alone let the typed text hang out of a callout.
    var editorHeight: (ref: NodeRef, height: CGFloat)?
    /// How the page's text editor draws the active block's text.
    var editorStyle = EditorStyle(font: .body, leading: 0, alignment: .leading)
    /// The page text editor's text view, for the hooks on it (`TextInputHooks`): Backspace at the text's start, "Comment"
    /// in its selection menu.
    @ObservationIgnored weak var editorTextView: UITextView?
    /// Text after "/" before the cursor (at block start or after whitespace, web parity); `nil` = no slash menu.
    private(set) var slashQuery: String?
    /// Character offset of the "/" in the active text.
    @ObservationIgnored private var slashOffset: Int?
    /// Insert menu from the keyboard toolbar "+": the "/" list, but inserting after the block.
    private(set) var showsPlusMenu = false
    /// The insert menu below the active block is open.
    var showsInsertMenu: Bool { slashQuery != nil || showsPlusMenu }
    /// Text after "@" before the cursor; `nil` = no mention suggestions.
    private(set) var mentionQuery: String?
    private(set) var mentionSuggestions: [MentionSuggestion] = []
    @ObservationIgnored private var suggestTask: Task<Void, Never>?
    /// Media picker for the UI; `mediaPlacement` (where files go) stays until the upload; a cancel need not reset it.
    private(set) var pendingMedia: MediaRequest?
    private(set) var mediaPlacement: BlockPlacement?
    /// Uploads running for this page (`upload`); the page shows "Uploading…", and `leave` keeps its engine open for them.
    var uploads: Int { connection.uploads }
    /// Open input sheet (status, math, embed); the active block stays active meanwhile.
    var editorSheet: EditorSheet?
    /// A file for the share sheet: "Download" in a block's menu (`BlockMenu`), shown by the page, which stays when the
    /// menu goes.
    var sharedFile: URL?
    /// Block from the math or embed sheet, inserted once the sheet has closed (`editorSheetDismissed`): switching
    /// editors while it slides away can leave a UIKit animation that never ends, or end editing.
    @ObservationIgnored private var blockAfterSheet: (node: PMNode, placement: BlockPlacement)?
    /// The emoji keyboard is open; the chosen emoji goes where `emojiTarget` says.
    var editsEmoji = false
    @ObservationIgnored private var emojiTarget: EmojiTarget?
    /// Into the active text at an offset ("/emoji"), or as a callout's icon (`pickCalloutIcon`).
    private enum EmojiTarget {
        case text(offset: Int)
        case calloutIcon(path: [Int])
    }

    /// What the emoji keyboard answered (`finishEmoji`): an emoji, its delete key, or closing without either.
    enum EmojiAnswer: Equatable {
        case picked(String)
        case removed
        case dismissed
    }
    /// Just after an emoji pick: keeps the block in edit mode until the emoji keyboard is fully gone.
    private(set) var emojiReturning = false
    /// The page should open in the app's web editor (Draw.io and Excalidraw drawings are made there).
    var requestsWebEditor = false
    private(set) var isCreatingBase = false
    /// Inline command from the floating "+": waits for the paragraph created for it at the end to be active.
    @ObservationIgnored private var pendingInlineCommand: InsertCommand?
    /// That command, run once its paragraph's editor has focus (`editorFocusChanged`): an emoji keyboard or sheet
    /// appearing sooner would take that focus away.
    @ObservationIgnored private var commandAfterFocus: (command: InsertCommand, ref: NodeRef)?
    /// Notice after an action (e.g. "Copied"); the page view shows it briefly.
    var notice: String?
    private(set) var errorMessage: String?
    /// Why the engine couldn't keep the unsent changes on the device (a full disk), until a later save keeps them.
    var unsentNotKept: String? { connection.unsentNotKept }
    /// The page's banner for it, while the server hasn't confirmed every change: once it has, nothing is at risk.
    var unsentWarning: String? { connection.unsentWarning }
    /// Block and time of the link just opened in its text, so the tap doesn't also open the editor.
    var linkTapped: (ref: NodeRef, at: Date)?
    /// The link sheet is open: its URL field takes focus, but editing the block doesn't end.
    var editsLink = false
    /// Same for the comment sheet for the selected text.
    var editsComment = false
    /// A sheet (or the emoji keyboard) has taken focus from the editor, but the block stays active.
    var editsInSheet: Bool { editsLink || editsComment || editorSheet != nil || editsEmoji || emojiReturning }
    /// The line a sheet was opened on, as the engine had it, and its cursor, once the engine ended beneath the sheet: edited
    /// again as soon as the engine is back (`adopt`), for what the sheet writes.
    @ObservationIgnored private var lineBehindSheet: (ref: NodeRef, base: PMNode, cursor: Int)?
    /// Set by the page view from the permissions.
    var canComment = false
    /// Read-only pages: toggle blocks the reader opened or closed, by path; not saved (web parity).
    var readerToggles: [[Int]: Bool] = [:]
    /// The tab chosen in each tabs block (`NodeRef.identity`), by the block's path; not saved.
    var shownTabs: [[Int]: String] = [:]

    /// The toggles opened and tabs chosen on `old`, the page's model before it loaded again, where the same block is still
    /// at their path.
    func takeReaderState(of old: DocumentModel) {
        let stays = { (path: [Int]) in old.document.node(at: path) == self.document.node(at: path) }
        readerToggles = old.readerToggles.filter { stays($0.key) }
        shownTabs = old.shownTabs.filter { stays($0.key) }
    }

    /// Only inline code is selected: it takes no link and no comment, as its mark excludes all others. A link would be gone
    /// with the next save, a comment would name no passage.
    var selectsOnlyCode: Bool {
        guard case .ranges(let ranges) = activeSelection.indices(in: activeText) else { return false }
        let runs = activeText[ranges].runs.filter { !activeText[$0.range].characters.isEmpty }
        return !runs.isEmpty && runs.allSatisfy { EditorText.isCode($0.attributes) }
    }

    /// Offers "Comment" for text selected in the active text block (the toolbar's button, the selection menu). Not while
    /// a sheet (link, comment) has focus: its text fields would get the menu item too.
    var canCommentOnSelection: Bool {
        guard canComment, !editsInSheet, let active, PMNode.editableTextTypes.contains(active.type),
              case .ranges(let ranges) = activeSelection.indices(in: activeText)
        else { return false }
        return ranges.ranges.contains { !$0.isEmpty } && !selectsOnlyCode
    }

    /// The comment `commentId` was deleted: its passage loses its mark, as on the web (`unsetComment`). The server's
    /// `comments/delete` leaves the page alone, so the passage stayed marked for everyone, and a tap on it opened nothing.
    /// From the text being edited too, saved first: its input would bring the mark back with its next save.
    func removeMarks(ofComment commentId: String) async {
        if active != nil {
            let marked = activeText.runs[DocmostAttributes.CommentAttribute.self].filter { $0.0 == commentId }.map(\.1)
            // Tracked, as any change of the text moves the cursor to its end otherwise (`EditorFormatting.transformRuns`).
            activeText.transform(updating: &activeSelection) { text in
                for range in marked {
                    text[range].docmost.comment = nil
                    text[range].docmost.commentResolved = nil
                }
            }
            if !marked.isEmpty {
                activeTextChanged()
                await flush()
            }
        }
        guard let engine else { return }
        report(await engine.unsetComment(commentId))
    }

    /// The comment `commentId` was resolved or opened again by someone who may edit the page: its passage says so, as the
    /// web's editor sets it (`setCommentResolved`). Docmost sets the mark itself only for those who may comment but not
    /// edit. In the text being edited too, saved first, as for a deleted comment's mark.
    func markComment(_ commentId: String, resolved: Bool) async {
        if active != nil {
            let marked = activeText.runs[DocmostAttributes.CommentAttribute.self].filter { $0.0 == commentId }.map(\.1)
            activeText.transform(updating: &activeSelection) { text in
                for range in marked { text[range].docmost.commentResolved = resolved ? true : nil }
            }
            if !marked.isEmpty {
                activeTextChanged()
                await flush()
            }
        }
        guard let engine else { return }
        report(await engine.setCommentResolved(commentId, resolved: resolved))
    }

    /// Where the cursor goes once the document holds the block at `path`, read in that block.
    private var pendingFocus: (path: [Int], cursor: (PMNode) -> CursorRequest)?
    /// A table edit is under way. It puts the cursor into a cell itself, so a document event meanwhile neither ends
    /// editing (the keyboard and its table row would go and come back) nor takes the edit for a collaborator's change.
    @ObservationIgnored private var editsTable = false
    /// The undo or redo under way. Steps take turns: ⌘Z held down repeats, and each step adopts the block the one before
    /// left.
    @ObservationIgnored private var historyStep: Task<Void, Never>?
    /// The block became active through Return or Backspace in the previous one: the page keeps its place and only
    /// keeps the caret visible, while a tapped block is centered.
    @ObservationIgnored private(set) var activatedByTyping = false
    /// Return and Backspace operations still running (quick typing overlaps them). They put the cursor where it goes
    /// themselves, so a document event meanwhile doesn't end editing when the block goes (leaving a list, joining
    /// blocks): its editor would vanish and the keyboard hide and show again. One that ends without placing it ends
    /// editing then, if the block is gone (`typingSwitchEnded`).
    @ObservationIgnored private var typingSwitches = 0
    /// Since when the last of them is over: the text view may still show the line before (`showsTheLine`).
    @ObservationIgnored private var switchedAt: ContinuousClock.Instant?
    /// Return is on its way, and its new line isn't the active one yet.
    @ObservationIgnored private var returnIsUnderway = false
    /// Keys typed meanwhile.
    @ObservationIgnored private(set) lazy var heldKeys = HeldKeys { [weak self] in
        self?.goesToAnotherLine ?? false
    } takeIn: { [weak self] in
        self?.takeInTypedText()
    } view: { [weak self] in
        self?.active == nil ? nil : self?.editorTextView
    }
    /// The active text when it last changed: a Markdown mark turns its line only when typing completed it, not when
    /// deleting what follows leaves one behind (`applyTypedShortcut`).
    @ObservationIgnored private var typedText = ""
    /// A paragraph is being added after the code being left (↓, three Returns): a repeated key adds no second one.
    @ObservationIgnored var leavesCode = false
    /// Return or Backspace is switching blocks; meanwhile the old editor briefly shows the line break as a second line.
    var isSwitchingByTyping: Bool { typingSwitches > 0 }
    @ObservationIgnored private var adoptsChange = false

    /// What the model needs from outside its page; tests change it.
    @ObservationIgnored var dependencies: Dependencies

    init(page: Page, initialDocument: PMNode?, engine: (any DocumentEngine)?, readOnlyReason: ReadOnlyReason?,
         dependencies: Dependencies = Dependencies()) {
        self.page = page
        self.dependencies = dependencies
        self.document = initialDocument ?? PMNode(json: page.content ?? .null) ?? PMNode(type: "doc")
        self.connection = EngineConnection(page: page, engine: engine, readOnlyReason: readOnlyReason)
        self.session = ActiveTextSession(engine: engine)
        connection.owner = self
        session.owner = self
    }

    var isEditable: Bool { engine != nil && isLive && readOnlyReason == nil }
    /// Nothing but an empty first line, as the web's `editor.isEmpty`: the page offers to start with a template or a
    /// database (`GetStartedRow`).
    var isBlank: Bool {
        let blocks = document.children
        return blocks.isEmpty || (blocks.count == 1 && blocks[0].type == "paragraph" && blocks[0].children.isEmpty)
    }
    /// No blocks, or read-only with one empty paragraph. Not `plainText`: a lone mention, image or divider is content.
    var showsEmptyPlaceholder: Bool {
        let blocks = document.children
        return blocks.isEmpty || (!isEditable && blocks.count == 1 && blocks[0].type == "paragraph" && blocks[0].children.isEmpty)
    }
    var status: EngineStatus { engine?.status ?? .idle }
    /// The server hasn't confirmed every change (`DocumentEngine.unconfirmedChanges`).
    var hasUnconfirmedChanges: Bool { connection.hasUnconfirmedChanges }
    /// The page as it shows while the server hasn't confirmed every change; nil once it has.
    var unsentDocument: PMNode? { hasUnconfirmedChanges ? document : nil }
    var participants: [EngineParticipant] { engine?.participants ?? [] }
    var topLevel: [NodeEntry] { NodeEntry.entries(document.children, parentPath: []) }
    /// Top-level blocks without the footnotes list (always last).
    var contentBlocks: [NodeEntry] { topLevel.filter { $0.node.type != "footnotes" } }
    /// What a person moves, arranges and deletes one by one: the top-level blocks, a list as its items, as the web's
    /// handle takes each item of a list. The arrange sheet's row indices refer to this list.
    var elements: [NodeEntry] {
        contentBlocks.flatMap { PMNode.listTypes.contains($0.node.type) ? NodeEntry.entries($0.node.children, parentPath: $0.ref.path) : [$0] }
    }

    // MARK: - Engine

    /// The engine's document the page shows, without local input over it: a refused save for a block no longer edited
    /// shows the block from it again.
    @ObservationIgnored private var engineDocument: PMNode?
    /// What `loaded` brought, until the engine sends its own document.
    @ObservationIgnored private var loadedDocument: PMNode?

    /// The page came from the server while its editor opens or stopped. Where the engine can't take the page, this shows:
    /// the saved copy the page began with stayed for good, without anyone's later changes. A live engine knows better.
    func loaded(_ document: PMNode) {
        guard !isLive else { return }
        loadedDocument = document
        if connection.refusedContent { connectionShowsLoaded() }
    }

    /// Opens the engine unless it is open: when the page appears, after `suspend`, and to retry a failed start.
    func resume() {
        connection.resume()
    }

    /// The page left the screen (closed, under a pushed page, tab switch); uploads still running keep its engine open.
    /// `title` names the page in what the app says of it from then on.
    func leave(title: String? = nil) {
        connection.leave(title: title)
    }

    /// Read-only until `resume` reopens the engine.
    @discardableResult
    func suspend() -> Task<Void, Never> {
        connection.suspend()
    }

    /// The app went to the background: keeps unsent changes as leaving the page would, with pending input.
    func saveUnsentChanges() async {
        await connection.saveUnsentChanges()
    }

    /// A connect of the engine that holds the page's changes until `releaseChanges` (`DocumentEngine.holdsChanges`): the
    /// page takes it (`takeHeldChanges`) and asks for its verification first. A value rather than a callback: a closure
    /// set by the page would keep the page's state, and with it this model, alive after the page is gone. A page left
    /// while an upload runs takes no hold: what the engine holds then (the upload's block) stays on the device with the
    /// unsent changes and goes once the page is opened again, where it can ask, as a verified page must.
    private(set) var heldChanges: EngineHold?

    /// The hold waiting for the page, once: a page that shows again doesn't ask twice.
    func takeHeldChanges() -> EngineHold? {
        guard let hold = heldChanges else { return nil }
        heldChanges = nil
        return hold
    }

    /// The page's changes may go out on `hold`'s connect.
    func releaseChanges(_ hold: EngineHold) {
        connection.release(hold)
    }

    /// Shows the engine's document with local input over it.
    private func show(_ incoming: PMNode) {
        engineDocument = incoming
        document = withOverrides(incoming)
    }

    /// Adopts the engine's document; local, unconfirmed changes take precedence.
    private func adopt(_ incoming: PMNode) {
        show(incoming)
        followMovedBlocks()
        // Every local change brings a document event, also those that bypass the session's saves (inserts, moves,
        // undo): unconfirmed, it is kept soon.
        connection.documentShown()
        if isEditable { editLineBehindSheet() }
        session.writeUnsaved(over: incoming)
        if let pendingFocus, let node = node(at: pendingFocus.path) {
            self.pendingFocus = nil
            activate(NodeRef(path: pendingFocus.path, node: node), node: node, cursor: pendingFocus.cursor(node), byKey: typingSwitches > 0)
            // Floating "+" inline command: runs once the new paragraph's editor has focus.
            if let command = pendingInlineCommand, let ref = active?.ref {
                pendingInlineCommand = nil
                commandAfterFocus = (command, ref)
            }
        }
        adoptCollaboratorsChangeIfAny()
        // What fits around the block, and what its table allows, may have changed.
        if active != nil { refreshAnswers() }
    }

    /// Only while the engine still has the line as it was, apart from the user's own input waiting for it: the sheet's offsets
    /// count in that text, and what it writes would go over a collaborator's new one, or into another line that took the
    /// place of one without an id. Not once the sheet is closed: the keyboard would come up by itself.
    private func editLineBehindSheet() {
        guard let line = lineBehindSheet else { return }
        lineBehindSheet = nil
        // Or as it was before or after a save that the engine ended on.
        let versions = ([line.base] + (session.unsaved[line.ref.identity]?.versions ?? [])).compactMap(\.self)
        guard editsInSheet, active == nil, let (path, sent) = engineDocument?.locate(line.ref),
              versions.contains(where: { looksTheSame(sent, $0) }), let node = node(at: path) else { return }
        activate(NodeRef(path: path, node: node), node: node, cursor: .offset(line.cursor))
    }

    /// The engine's version of the block being edited differs from the one its editor text was made from (a
    /// collaborator's change), and nothing of the user's waits for it or would break: no pending save, no Return or
    /// Backspace on its way, no sheet holding ranges of the text, no marked text (dictation, Japanese input).
    private func collaboratorChangedActiveBlock() -> Bool {
        guard let active, let base = session.base, session.overrides[active.ref.identity] == nil, typingSwitches == 0, !editsInSheet,
              editorTextView?.markedTextRange == nil, let (_, node) = document.locate(active.ref)
        else { return false }
        return !looksTheSame(node, base)
    }

    /// Whether two versions of a block look the same in the editor; the engine's JSON can differ in details from the app's
    /// (it fills in attributes the app leaves out, such as a new link's `rel` or a new line break's direction), so inline
    /// content compares as the editor shows it.
    func looksTheSame(_ a: PMNode, _ b: PMNode) -> Bool {
        guard a.type == b.type, a.attrs == b.attrs else { return false }
        if a.type == "codeBlock" { return a.plainText == b.plainText }
        return shownInlines(a.children) == shownInlines(b.children)
    }

    /// The inlines as the editor shows them: without their marks and line breaks' attributes as stored
    /// (`InlineAttributedText`), which a save writes back.
    private func shownInlines(_ inlines: [PMNode]) -> [PMNode] {
        var text = Self.editorText(from: inlines)
        text.docmost.storedMarks = nil
        text.docmost.storedBreak = nil
        return Self.inlines(from: text, base: activeFont)
    }

    /// Shows a collaborator's change of the block being edited; the cursor moves with the text around it. From the
    /// engine's current document: a document event from before the user's own last save would roll the editor back.
    private func adoptCollaboratorsChange() async {
        defer { adoptsChange = false }
        guard let engine, let latest = await engine.currentDocument() else { return }
        show(latest)
        followMovedBlocks()
        guard collaboratorChangedActiveBlock() else { return }
        adoptActiveBlock(followingChange: true)
    }

    /// Focuses `path` once the operation that created it is applied; set earlier, `pendingFocus` could hit the old
    /// block in a document event still in flight (e.g. from the commit just before).
    private func focusAfterOperation(_ path: [Int], _ cursor: CursorRequest) async {
        await focusAfterOperation(path) { _ in cursor }
    }

    /// Focuses where Return or Backspace left the cursor (`EngineCursor`); its offset counts as the engine's do, read in
    /// the block it lands in.
    private func focusAfterOperation(_ cursor: EngineCursor) async {
        await focusAfterOperation(cursor.path) { .offset(Self.editorOffset(in: $0, at: cursor.offset)) }
    }

    private func focusAfterOperation(_ path: [Int], cursor: @escaping (PMNode) -> CursorRequest) async {
        guard let latest = await engine?.currentDocument() else { return }
        pendingFocus = (path, cursor)
        adopt(latest)
        // Not in the engine's current document (gone again at once): a later block there, e.g. a collaborator's, must
        // not jump into editing.
        pendingFocus = nil
    }

    /// Shows and returns whether a block operation applied. A refusal carries no reason (e.g. a block a collaborator
    /// just deleted or changed), hence one fixed message; the next applied change clears it, but a refused save's only
    /// the next save (a table edit or a conversion, which sends the input first, must not hide it). No engine to take it
    /// says nothing: the restart shows in the status, and input waits for it (`ActiveTextSession`).
    @discardableResult
    private func report(_ result: EngineResult) -> Bool {
        switch result {
        case .applied: if !session.saveRefused { errorMessage = nil }
        case .refused: errorMessage = String(localized: "The change could not be applied.")
        case .unavailable: break
        }
        return result.isApplied
    }

    private func typingSwitchEnded() {
        typingSwitches -= 1
        guard typingSwitches == 0 else { return }
        switchedAt = .now
        returnIsUnderway = false
        followMovedBlocks()
        // A collaborator's change a document event brought meanwhile shows now: it waited for the key, and without another
        // event it stayed hidden. Backspace in a line the page had empty can join their words into the block before.
        adoptCollaboratorsChangeIfAny()
    }

    /// Shows a collaborator's change of the block being edited, if there is one that nothing of the user's waits for
    /// (`collaboratorChangedActiveBlock`).
    private func adoptCollaboratorsChangeIfAny() {
        guard !adoptsChange, !editsTable, collaboratorChangedActiveBlock() else { return }
        adoptsChange = true
        Task { await adoptCollaboratorsChange() }
    }

    /// The active block follows by its UniqueID when its path shifts; otherwise the editor would edit another block.
    private func followMovedBlocks() {
        if let active, let id = active.ref.id, node(at: active.ref.path)?.string("id") != id {
            // Not where it was: found by its id, if that is the only block with it (`locate`).
            if let path = document.locate(active.ref)?.path {
                self.active = Active(ref: NodeRef(path: path, id: id), type: active.type, attrs: active.attrs, itemPath: enclosingItemPath(path))
                // The blocks before it changed: the mark may be on another block now.
                unmark()
            } else if !editsTable && typingSwitches == 0 {
                // A collaborator deleted it. Its editor used to vanish with it; the page's one editor stays, so end here.
                session.overrides[active.ref.identity] = nil
                session.cancelCommit()
                endEditing()
            }
        }
        // Without an id (code block, toggle title), another block type or none at the path means a collaborator
        // added or removed a block before it; its input would replace that block, so editing ends unsaved. Not while
        // a key is on its way: Backspace turns an empty code block into a paragraph, which takes the cursor next
        // (ending here hid the keyboard in between); the key's end asks again (`typingSwitchEnded`).
        if let marked = markedBlockPath, !isMarkedBlock(node(at: marked)) { unmark() }
        if let active, active.ref.id == nil, node(at: active.ref.path)?.type != active.type, !editsTable, typingSwitches == 0 {
            session.overrides[active.ref.identity] = nil
            session.cancelCommit()
            endEditing()
        }
    }

    // MARK: - Active text

    /// `byKey`: where Return or Backspace put the cursor, not where the user went.
    func activate(_ ref: NodeRef, node: PMNode, cursor: CursorRequest = .end, byKey: Bool = false) {
        // Only text and code: the editor's text would replace any other block (a list, quote or image) on the next key.
        guard isEditable, PMNode.editableTextTypes.contains(node.type) || node.type == "codeBlock" else { return }
        if active?.ref == ref || extendsBlockRangeByVoiceOver(to: ref.path) { return }
        if byKey { returnIsUnderway = false } else if !heldKeys.isTyping { typeHeldKeys() }
        if active != nil { session.commitPendingNow() }
        deselectBlock()
        // Another block before the command's had focus: it goes nowhere.
        if commandAfterFocus?.ref != ref { commandAfterFocus = nil }
        let itemPath = enclosingItemPath(ref.path)
        activeBlockFrame = .zero
        activatedByTyping = typingSwitches > 0
        active = Active(ref: ref, type: node.type, attrs: node.attrs, itemPath: itemPath)
        session.show(node, as: node.type == "codeBlock" ? AttributedString(node.plainText) : Self.editorText(from: node.children))
        typedText = String(activeText.characters)
        // The page's one editor keeps its selection from block to block; the old indices don't fit this text.
        activeSelection = AttributedTextSelection(insertionPoint: activeText.endIndex)
        slashQuery = nil
        showsPlusMenu = false
        mentionQuery = nil
        mentionSuggestions = []
        cursorRequest = cursor
        refreshAnswers()
    }

    /// Editor instance with focus (see `editorFocusChanged`).
    @ObservationIgnored private var focusedEditor: UUID?

    /// Focus change of a text or code editor. Losing focus ends editing only if no instance regains it shortly:
    /// SwiftUI sometimes rebuilds the editor (e.g. scrolled into view in the lazy list); the new one takes focus back.
    func editorFocusChanged(_ focused: Bool, instance: UUID, ref: NodeRef) {
        if focused {
            focusedEditor = instance
            if let pending = commandAfterFocus, pending.ref == ref, active?.ref == ref {
                commandAfterFocus = nil
                insertInline(pending.command, at: activeText.characters.count)
            }
            return
        }
        if focusedEditor == instance { focusedEditor = nil }
        if active?.ref == ref {
            guard !editsInSheet else { return }
            Task { @MainActor [weak self, clock = dependencies.clock] in
                try? await clock.sleep(for: .milliseconds(150))
                guard let self, self.active?.ref == ref, self.focusedEditor == nil, !self.editsInSheet else { return }
                self.deactivate()
            }
        }
    }

    func deactivate() {
        typeHeldKeys()
        endEditing()
    }

    /// The line is being left while keys wait (`HeldKeys`): they go into it, to be saved with it. Return's new line isn't
    /// there yet, so what was typed for it goes behind a break here.
    private func typeHeldKeys() {
        let keys = heldKeys.takeAll()
        guard let active, !keys.isEmpty else { return }
        let index = switch cursorRequest {
        case .start: activeText.startIndex
        case .offset(let offset): activeText.characters.index(activeText.startIndex, offsetBy: min(offset, activeText.characters.count))
        case .end, .point: activeText.endIndex
        case nil: returnIsUnderway ? activeText.endIndex : insertionIndex()
        }
        let lineEnd: Character = active.type == "codeBlock" ? "\n" : InlineAttributedText.lineBreak
        var before = AttributedString(activeText[..<index])
        let after = AttributedString(activeText[index...])
        if returnIsUnderway { before.append(AttributedString(String(lineEnd))) }
        for key in keys {
            switch key {
            case .text(let text): before.append(AttributedString(text))
            case .delete: if !before.characters.isEmpty { before.characters.removeLast() }
            case .action: break
            }
        }
        // Also a Return that the page hasn't taken in yet (`activeTextChanged`).
        while let end = before.characters.firstIndex(where: { Self.isLineEnd($0) && $0 != lineEnd }) {
            before.characters.replaceSubrange(end...end, with: [lineEnd])
        }
        activeText = before + after
        cursorRequest = nil
        // Counted from the end: an accent typed joins the character before it.
        activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.endIndex, offsetBy: -after.characters.count))
        typedText = String(activeText.characters)
        session.scheduleCommit()
    }

    private func endEditing() {
        guard active != nil else { return }
        session.commitPendingNow()
        unmark()
        // Its emoji keyboard goes with it: for a callout a collaborator deleted, the pick went to the one in its place.
        emojiTarget = nil
        editsEmoji = false
        commandAfterFocus = nil
        active = nil
        session.base = nil
        editorHeight = nil
        slashQuery = nil
        showsPlusMenu = false
        mentionQuery = nil
        mentionSuggestions = []
    }

    /// Tap below the last block: cursor to its end if it is text, else a new paragraph at the end.
    func activateTrailing() async {
        guard blockRange == nil else { return deselectBlock() }
        guard isEditable else { return }
        if let last = contentBlocks.last, PMNode.editableTextTypes.contains(last.node.type) {
            if active?.ref == last.ref {
                cursorRequest = .end
            } else {
                activate(last.ref, node: last.node, cursor: .end)
            }
        } else {
            await insertTemplate(.paragraph, placement: .end)
        }
    }

    /// What the active text block shows while it is empty, as the web's placeholders do (Docmost's `Placeholder`): the
    /// hint at "/" in a paragraph, "Heading 1" to "Heading 3" in a heading, "Toggle title" in a toggle's title. None in a
    /// code block. On an empty line the "/" menu was easy to miss, above all on an iPhone.
    var activePlaceholder: LocalizedStringResource? {
        guard let active else { return nil }
        return Self.placeholder(type: active.type, level: active.attrs?["level"]?.intValue ?? 1,
                                parentType: node(at: Array(active.ref.path.dropLast()))?.type)
    }

    /// The web's placeholder of an empty text block of `type` in a block of `parentType`; a paragraph in a column, table
    /// cell, callout, quote or footnote gets the short one there.
    static func placeholder(type: String, level: Int, parentType: String?) -> LocalizedStringResource? {
        switch type {
        case "heading": "Heading \(level)"
        case "detailsSummary": "Toggle title"
        case "paragraph": shortPlaceholderParents.contains(parentType ?? "") ? "Write…" : "Write anything. Enter “/” for commands"
        default: nil
        }
    }

    private static let shortPlaceholderParents: Set<String> = ["column", "tableCell", "tableHeader", "callout", "blockquote", "footnote"]

    // MARK: Alignment and indentation

    /// The types around the active paragraph or heading, outside tables: what alignment and indentation go by. Nil for
    /// other blocks, and in a table (also in a list in one), whose own row aligns cells, rows and columns.
    private var activeParagraphAncestors: Set<String>? {
        guard let active, ["paragraph", "heading"].contains(active.type) else { return nil }
        let ancestors = document.ancestorTypes(of: active.ref.path)
        return ancestors.isDisjoint(with: ["tableCell", "tableHeader"]) ? ancestors : nil
    }

    /// Whether the toolbar aligns the active block (TipTap's TextAlign, as the web's alignment menu).
    var alignsActiveBlock: Bool { activeParagraphAncestors != nil }

    /// The active block's alignment; left where none is set, as the web shows it.
    var activeAlignment: TextAlign {
        active?.attrs?["textAlign"]?.stringValue.flatMap(TextAlign.init(rawValue:)) ?? .left
    }

    func alignActive(_ align: TextAlign) async {
        guard alignsActiveBlock, let active else { return }
        await setAttributes(of: active.ref, ["textAlign": .string(align.rawValue)])
    }

    /// Whether the active paragraph or heading can move a step in or out (Docmost's Indent, which Tab and Shift-Tab and
    /// the web's toolbar run: 0 to 8 steps). Nil where the web doesn't indent: in a list item (its buttons move the item
    /// instead) and in a table.
    var activeIndentSteps: (indent: Bool, outdent: Bool)? {
        guard let ancestors = activeParagraphAncestors, ancestors.isDisjoint(with: ["listItem", "taskItem"]) else { return nil }
        return (activeIndent < Self.maxIndent, activeIndent > 0)
    }

    /// A step in or out from where the block shows (`activeIndent`), kept within 0 to 8 as the web's commands keep it.
    func indentActive(inward: Bool) async {
        guard let steps = activeIndentSteps, inward ? steps.indent : steps.outdent, let active else { return }
        await setAttributes(of: active.ref, ["indent": .number(Double(activeIndent + (inward ? 1 : -1)))])
    }

    /// The active block's indentation as it shows: within 0 to 8 (`TextNodeView`), also where another client stored
    /// more or less (Engine/FORMAT.md doesn't limit it outside lists and tables).
    private var activeIndent: Int { min(max(active?.attrs?["indent"]?.intValue ?? 0, 0), Self.maxIndent) }
    private static let maxIndent = 8

    /// Path of the active block's nearest ancestor of the given type (e.g. a callout).
    func activeAncestorPath(ofType type: String) -> [Int]? {
        active.flatMap { document.ancestorPath(of: $0.ref.path, types: [type]) }
    }

    /// The lists, boxes and tables around the block at `path`, the nearest first.
    func containers(around path: [Int]) -> [NodeRef] {
        document.barContainers(of: path).compactMap { path in node(at: path).map { NodeRef(path: path, node: $0) } }
    }

    /// Those around it with no line for the cursor, such as columns with only images: the keyboard bar can't offer their
    /// actions, so the blocks in them do (`ContainerActions`).
    func containersWithoutCursor(around path: [Int]) -> [NodeRef] {
        containers(around: path).filter { node(at: $0.path)?.holdsCursor == false }
    }

    /// Those around the active block: the keyboard bar offers their actions.
    var activeContainers: [NodeRef] { active.map { containers(around: $0.ref.path) } ?? [] }

    /// Sets attributes of a block (`NodeRef(path:id: nil)` targets it by position).
    @discardableResult
    func setAttributes(of ref: NodeRef, _ attributes: [String: JSONValue]) async -> EngineResult {
        guard let engine else { return .unavailable }
        // The active block's commits are built from its attrs; a stale copy would write the old value back.
        if let active, active.ref.path == ref.path {
            var attrs = active.attrs ?? [:]
            attrs.merge(attributes) { $1 }
            self.active = Active(ref: active.ref, type: active.type, attrs: attrs, itemPath: active.itemPath)
            if session.overrides[active.ref.identity] != nil { session.scheduleCommit() }
        }
        // The marked block changed by its own menu (aligned, its alt text) stays marked, also while the document still
        // shows the value before, or when the engine refuses it: the mark goes when the block changes otherwise.
        if ref.path == markedBlockPath { markedChanges.formUnion(attributes.keys) }
        let result = await engine.setAttributes(ref.target, attributes: attributes)
        report(result)
        return result
    }

    /// Backspace with the cursor at the text's start (`TextInputHooks`; the text doesn't change, so `activeTextChanged`
    /// can't notice it): joins the block with the one before, as on the web, where an empty code block becomes a
    /// paragraph (one with code keeps the key). False leaves the key to the text view.
    func backspaceAtStart() -> Bool {
        guard let active, active.type != "codeBlock" || activeCode.isEmpty else { return false }
        typingSwitches += 1
        Task {
            defer { typingSwitchEnded() }
            await joinBackward(active)
        }
        return true
    }

    /// Does `act` (an editor key, undo) behind the keys that wait; those after it wait for the text view to show it.
    func afterHeldKeys(_ act: @escaping @MainActor () -> Void) {
        let held = heldKeys.take(.action { [weak self] in
            act()
            self?.switchedAt = .now
        })
        if !held { act() }
    }

    /// What was typed, if SwiftUI hasn't reported it yet (`activeTextChanged`): it reports a change once an update, and one
    /// that comes at the wrong moment only with the next. A Return then stayed in its line until another key came.
    private func takeInTypedText() {
        guard let active, active.type != "codeBlock", String(activeText.characters) != typedText else { return }
        activeTextChanged()
    }

    /// Editing is on its way to another line, or to this one as another block: a key typed now waits (`HeldKeys`).
    private var goesToAnotherLine: Bool {
        if typingSwitches > 0 { return true }
        // Return or a mark in the text view, which the page hears of only with SwiftUI's next update (`activeTextChanged`).
        if let active, active.type != "codeBlock", let text = editorTextView?.text, text != typedText,
           text.contains(where: Self.isLineEnd) || typedShortcut(in: active, typedAfter: typedText) != nil { return true }
        guard let since = switchedAt, active != nil else { return false }
        // The caret waits for the text view. That one not for good, should it show the line otherwise than the page has it.
        // Nor at once when it does: SwiftUI's next update could still put the text back it had for the one before.
        let passed = since.duration(to: .now)
        if cursorRequest != nil || passed < .milliseconds(50) || !showsTheLine && passed < .seconds(1) { return true }
        switchedAt = nil
        return false
    }

    /// The text view shows the active text and its caret.
    private var showsTheLine: Bool {
        guard let view = editorTextView, view.isFirstResponder, view.text == String(activeText.characters) else { return false }
        guard case .insertionPoint(let index) = activeSelection.indices(in: activeText) else { return true }
        return view.selectedRange == NSRange(location: String(activeText[..<index].characters).utf16.count, length: 0)
    }

    /// Called after every `activeText` change: Return or typing.
    func activeTextChanged() {
        unmark()
        guard let active, active.type != "codeBlock" else { return }
        let characters = activeText.characters
        let typedBefore = typedText
        typedText = String(characters)
        let grew = characters.count > typedBefore.count
        if let newline = characters.firstIndex(where: Self.isLineEnd) {
            // Return with the slash menu open picks the first enabled item (web parity); the line break is dropped.
            if slashQuery != nil, let first = insertMatches.first(where: isEnabled) {
                let offset = characters.distance(from: characters.startIndex, to: newline)
                activeText.removeSubrange(newline..<characters.index(after: newline))
                activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.startIndex, offsetBy: offset))
                perform(first)
                return
            }
            // Right away: the editor would show the line break as a second line until the next update.
            Task.immediate {
                typingSwitches += 1
                returnIsUnderway = true
                defer { typingSwitchEnded() }
                await handleReturn(active)
            }
            return
        }
        // Typing closes the "+" menu; the slash menu follows the text.
        showsPlusMenu = false
        updateSlashQuery()
        updateMentionQuery()
        guard session.textChangeIsInput() else { return }
        let cursor = activeText.characters.distance(from: activeText.startIndex, to: insertionIndex())
        let hints = TemplateHints.reached(in: activeText, typedBefore: typedBefore, cursor: cursor)
        if !hints.isEmpty {
            // Pending like typing until then; taken away once SwiftUI's update is done, as a typed mark (`turnLine`).
            session.scheduleCommit()
            Task { removeHints(hints) }
            return
        }
        if grew, applyTypedShortcut(in: active, typedAfter: typedBefore) { return }
        session.scheduleCommit()
    }

    /// Takes the template hints typing reached away (`TemplateHints`), the typed text staying where it went: through the
    /// editor's text view while it shows the line, so the caret stays where the keys go, as for a typed mark
    /// (`removeMark`). Not while the keyboard composes text: the next change, once it is done, asks again for a hint
    /// typed into.
    private func removeHints(_ hints: Set<String>) {
        let ranges = TemplateHints.runs(in: activeText).filter { hints.contains($0.value) }.flatMap(\.ranges)
            .sorted { $0.lowerBound > $1.lowerBound }
        guard !ranges.isEmpty, editorTextView?.markedTextRange == nil else { return }
        let characters = Array(activeText.characters)
        if let view = editorTextView, view.isFirstResponder, view.text == String(characters) {
            var selected = view.selectedRange
            // Not for the text view's undo, as a typed mark: the engine's undo takes the typing back with its hint.
            view.undoManager?.disableUndoRegistration()
            for range in ranges {
                let start = String(characters[..<range.lowerBound]).utf16.count
                let length = String(characters[range]).utf16.count
                guard let from = view.position(from: view.beginningOfDocument, offset: start),
                      let to = view.position(from: from, offset: length), let textRange = view.textRange(from: from, to: to)
                else { continue }
                view.replace(textRange, withText: "")
                if start < selected.location { selected.location -= min(length, selected.location - start) }
            }
            view.undoManager?.enableUndoRegistration()
            view.selectedRange = selected
        } else {
            var caret = activeText.characters.distance(from: activeText.startIndex, to: insertionIndex())
            for range in ranges {
                let lower = activeText.characters.index(activeText.startIndex, offsetBy: range.lowerBound)
                activeText.removeSubrange(lower..<activeText.characters.index(lower, offsetBy: range.count))
                if range.lowerBound < caret { caret -= min(range.count, caret - range.lowerBound) }
            }
            activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.startIndex, offsetBy: caret))
        }
        typedText = String(activeText.characters)
        session.scheduleCommit()
    }

    /// A Markdown mark just typed at a paragraph's start ("- ", "1. ", "[] ", "# ", "> ", "``` ", "---") turns the line
    /// into its block, as the web's input rules do: the mark goes, and the line becomes what "/" would make of it, where
    /// the engine says it can (`conversionTemplates`). Not in a list item, where a list kind would switch the whole
    /// list (the web nests a list there). False when there is no mark, or nothing to turn into: the text stays as typed.
    /// `typedBefore` is the text before the change: the mark must be one its typing completed (`typedShortcut`).
    private func applyTypedShortcut(in active: Active, typedAfter typedBefore: String) -> Bool {
        guard let found = typedShortcut(in: active, typedAfter: typedBefore) else { return false }
        let end = activeText.characters.index(activeText.startIndex, offsetBy: found.length)
        let mark = AttributedString(activeText[activeText.startIndex..<end])
        slashQuery = nil
        slashOffset = nil
        // Pending like typing until then: editing that moves on first saves the line as typed.
        session.scheduleCommit()
        // Once SwiftUI's update is done (`turnLine`).
        typingSwitches += 1
        Task {
            defer { typingSwitchEnded() }
            await turnLine(active, by: found.shortcut, mark: mark)
        }
        return true
    }

    /// The mark that typing completed in the active line, if the line can turn into its block (`applyTypedShortcut`).
    private func typedShortcut(in active: Active, typedAfter typedBefore: String) -> (shortcut: TriggerParser.Shortcut, length: Int)? {
        let typedFrom = zip(typedBefore, activeText.characters).prefix { $0 == $1 }.count
        // Not while the keyboard composes text (Japanese input, dictation): the line would change under it.
        guard active.type == "paragraph", active.itemPath == nil, editorTextView?.markedTextRange == nil,
              case .insertionPoint(let cursor) = activeSelection.indices(in: activeText),
              let found = TriggerParser.typedShortcut(in: activeText, typedFrom: typedFrom, cursor: cursor)
        else { return nil }
        switch found.shortcut {
        case .block(let template):
            return conversionTemplates.contains(template) ? found : nil
        case .divider:
            // Where "/divider" takes an empty line's place: the mark is all the line holds.
            return activeText.characters.count == found.length && [.topLevel, .container].contains(insertLocation(of: active))
                && activeAnswers?.inPlaceOfBlock.contains("horizontalRule") ?? true ? found : nil
        }
    }

    /// Takes the mark typed at the line's start away and turns the line (`applyTypedShortcut`), after SwiftUI's update
    /// that reported the mark: within it, the text view's change reached the editor's bindings only after the update and
    /// in steps, so keys typed meanwhile went where the caret was in between ("iMdste…l" in test94). Not if the line
    /// changed since in another way: editing moved on, the mark went, or text came after a divider's mark.
    private func turnLine(_ active: Active, by shortcut: TriggerParser.Shortcut, mark: AttributedString) async {
        guard self.active?.ref.identity == active.ref.identity, activeText.characters.starts(with: mark.characters) else { return }
        if case .divider = shortcut, activeText.characters.count != mark.characters.count { return }
        removeMark(length: mark.characters.count)
        typedText = String(activeText.characters)
        // Saved like typing: the engine turns the line it has, without the mark.
        session.scheduleCommit()
        switch shortcut {
        case .block(let template):
            await convertWhileTyping(active, to: template, mark: mark)
        case .divider:
            // Waited for, as what is typed next goes into the line below it.
            await insertBlocks([PMNode(type: "horizontalRule")], placement: .replaceOrAfter(active.ref), focus: .after)
        }
    }

    /// Takes the mark of `length` characters at the line's start away, the caret staying after what follows it. Through
    /// the editor's text view while it shows the line, so the caret stays where the keys go. Taken away on the page's
    /// text, with the caret set there, both reached the text view only with SwiftUI's next update: a key before it
    /// brought the mark back, or stood behind the caret, so the next one went in before it (test94, whose keys come
    /// about 6 ms apart: "- Mdliste…", "dliste…M").
    private func removeMark(length: Int) {
        let start = activeText.startIndex
        let end = activeText.characters.index(start, offsetBy: length)
        let markLength = String(activeText[start..<end].characters).utf16.count
        // For the run in which letters typed with a mark come out of order again (test94: three whole runs in November
        // 2026, in no probe): which way the mark went and why, without any of the text.
        let known = editorTextView != nil, first = editorTextView?.isFirstResponder ?? false
        let same = editorTextView?.text == String(activeText.characters)
        func note(_ way: String) {
            AppLog.ui.notice("Mark of \(length) taken away in the \(way, privacy: .public): text view known \(known), first responder \(first), holds the page's text \(same), \(self.activeText.characters.count - length) after the mark")
        }
        if let view = editorTextView, view.isFirstResponder, view.text == String(activeText.characters),
           let markEnd = view.position(from: view.beginningOfDocument, offset: markLength),
           let range = view.textRange(from: view.beginningOfDocument, to: markEnd) {
            note("text view")
            let selected = view.selectedRange
            // Not for the text view's undo: the engine undoes the line's turn, and the text view's would bring the mark
            // back into the turned line.
            view.undoManager?.disableUndoRegistration()
            view.replace(range, withText: "")
            view.undoManager?.enableUndoRegistration()
            // `replace` puts the caret where the mark was, as typing over it does: back after what was typed since. The
            // editor's bindings take both from the text view at once.
            view.selectedRange = NSRange(location: max(selected.location - markLength, 0), length: selected.length)
            return
        }
        note("page")
        let caret = max(activeText.characters.distance(from: start, to: insertionIndex()) - length, 0)
        activeText.removeSubrange(start..<end)
        activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.startIndex, offsetBy: caret))
    }

    /// Turns the line being edited into `template` while it stays the block being edited: after a Markdown mark typed at
    /// its start (`mark`), typing goes on at once, and what is typed before the engine has answered stays (a conversion
    /// from the toolbar ends editing and starts it again in the new block, which drops such letters). The line is where
    /// the engine puts the cursor, the new block's first line: there the page takes its new place and type, also a code
    /// block's, which has no id to follow. Refused, the mark comes back: the line is what was typed.
    private func convertWhileTyping(_ active: Active, to template: BlockTemplate, mark: AttributedString) async {
        guard let engine else { return }
        typingSwitches += 1
        defer { typingSwitchEnded() }
        // Its input goes first: the engine turns the line it has.
        await flush()
        let asked = ContinuousClock.now, lengthAsked = activeText.characters.count, viewAsked = editorTextView.map(ObjectIdentifier.init)
        defer {
            AppLog.ui.notice("Mark: turning the line ended after \(Int((ContinuousClock.now - asked) / .milliseconds(1))) ms, the line \(self.activeText.characters.count - lengthAsked) longer than when asked, same text view \(self.editorTextView.map(ObjectIdentifier.init) == viewAsked)")
        }
        let result = await engine.convert(active.ref.target, to: template.rawValue)
        guard case .moved(let cursor) = result else {
            if result == .refused { report(.refused) }
            guard self.active?.ref.identity == active.ref.identity else { return }
            activeText.transform(updating: &activeSelection) { $0.insert(mark, at: $0.startIndex) }
            typedText = String(activeText.characters)
            session.scheduleCommit()
            return
        }
        report(.applied)
        guard let latest = await engine.currentDocument() else { return }
        adopt(latest)
        // The line as the engine holds it, not as the page shows it with the letters typed meanwhile over it: taken as
        // the base, those letters looked deleted by someone else to the next save, and went.
        guard let current = self.active, current.ref.identity == active.ref.identity,
              let node = node(at: cursor.path, in: engineDocument), PMNode.editableTextTypes.contains(node.type) || node.type == "codeBlock"
        else { return }
        let typedSince = session.overrides[current.ref.identity] != nil
        session.cancelCommit()
        session.overrides[current.ref.identity] = nil
        self.active = Active(ref: NodeRef(path: cursor.path, node: node), type: node.type, attrs: node.attrs, itemPath: enclosingItemPath(cursor.path))
        // What the engine holds is what the next save starts from; letters typed meanwhile go out as the new type.
        session.base = node
        if typedSince { session.scheduleCommit() }
    }

    /// Called after every `activeSelection` change. The "/" and "@" lists follow the cursor: moved away from their query
    /// without typing, they close. Typed text takes the previous character's link and comment, but at their edge it
    /// continues outside them, as on the web (neither mark is inclusive).
    func activeSelectionChanged() {
        updateSlashQuery()
        updateMentionQuery()
        // Not while the keyboard composes text: a selection set then leaves the unfinished letters in the line.
        guard editorTextView?.markedTextRange == nil, let unlinked = EditorText.pastLink(activeSelection, in: activeText) else { return }
        activeSelection = unlinked
    }

    // MARK: - Mentions

    private func updateMentionQuery() {
        guard let active, active.type != "codeBlock", slashQuery == nil,
              let newQuery = TriggerParser.mention(in: activeText, cursor: insertionIndex())?.query
        else {
            mentionQuery = nil
            return
        }
        guard newQuery != mentionQuery else { return }
        mentionQuery = newQuery
        suggestTask?.cancel()
        suggestTask = Task { [weak self, clock = dependencies.clock] in
            try? await clock.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, let suggest = self.dependencies.suggest else { return }
            if let result = try? await suggest(newQuery), self.mentionQuery == newQuery {
                self.mentionSuggestions = MentionSuggestion.from(result)
            }
        }
    }

    /// Replaces "@query" before the cursor with a mention.
    func insertMention(_ suggestion: MentionSuggestion) {
        guard let query = mentionQuery else { return }
        let cursor = insertionIndex()
        // Only "@query" right before the cursor is replaced, as for "/": anything else would turn other text (or a
        // mention) into the new mention.
        guard let start = activeText.characters.index(cursor, offsetBy: -(query.count + 1), limitedBy: activeText.startIndex),
              String(activeText[start..<cursor].characters) == "@" + query
        else {
            mentionQuery = nil
            mentionSuggestions = []
            return
        }
        let node = NodeFactory.mention(entityType: suggestion.kind == .user ? "user" : "page", entityId: suggestion.entityId,
                                       label: suggestion.title, slugId: suggestion.slugId, creatorId: dependencies.currentUserId)
        var run = Self.editorText(from: [node])
        run.append(AttributedString(" "))
        let insertedCount = run.characters.count
        let offset = activeText.characters.distance(from: activeText.startIndex, to: start)
        activeText.transform(updating: &activeSelection) { text in
            text.replaceSubrange(start..<cursor, with: run)
        }
        let newIndex = activeText.characters.index(activeText.startIndex, offsetBy: min(offset + insertedCount, activeText.characters.count))
        activeSelection = AttributedTextSelection(insertionPoint: newIndex)
        mentionQuery = nil
        mentionSuggestions = []
        session.scheduleCommit(debounce: .zero)
    }

    // MARK: - What the engine says

    /// The engine's answers about the active block, for the menus, the table row of the keyboard toolbar and Backspace,
    /// which show at once: which block types fit where new blocks go, which cards and inline databases can take its
    /// line's place, which table commands apply to its cell, what Backspace at its start does, what it can turn into.
    /// The app kept its own copy of these rules, and it drifted: a synced block was offered page breaks and databases it
    /// can't hold. Asked when a block becomes active and after each document; nil until answered, and for another block.
    struct EngineAnswers: Equatable {
        /// The active block's identity they are for.
        let identity: String
        /// Block types that fit after the active block, and in its place (an empty line a new block replaces), where
        /// "/" puts them at the top level and in containers.
        var afterBlock: Set<String> = []
        var inPlaceOfBlock: Set<String> = []
        /// Block types that fit after its top-level block, where "+" puts them, and "/" in lists and table cells.
        var afterTopLevel: Set<String> = []
        /// Cards and inline databases that can take the place of its line (a paragraph's).
        var inLine: Set<InLine> = []
        /// Table commands, by name, that apply to its cell.
        var tableCommands: Set<String> = []
        /// What Backspace at its start does, empty and with text (`joinBackward` shows it at once).
        var backspace: BackspacePlans?
        /// What it can turn into where it is: `BlockTemplate` raw values, and "syncedBlock".
        var conversions: Set<String>?
        /// Whether its list item can go a level in and out (the toolbar's indent buttons); nil outside a list item.
        var itemLevels: ItemLevels?
    }

    /// A card or inline database in place of a paragraph, with the paragraph's text before and after it, or not
    /// (`blockReplacement`).
    struct InLine: Hashable {
        let type: String
        let textBefore: Bool
        let textAfter: Bool
    }

    private(set) var answers: EngineAnswers?

    /// The block without content (an image, a divider, a formula …) right before the empty line being edited, which
    /// Backspace there marked, as the web selects it: the next Backspace removes it, anything else leaves it.
    private(set) var markedBlockPath: [Int]?
    /// The marked block as it was: changed or gone (a collaborator, an undo), the mark goes, so that the next Backspace
    /// doesn't remove what took its place.
    @ObservationIgnored private var markedBlock: PMNode? {
        didSet { markedChanges = [] }
    }
    /// The attributes the marked block's own menu changed (`setAttributes`).
    @ObservationIgnored private var markedChanges: Set<String> = []

    /// The marked block, unchanged but for what its menu changed.
    private func isMarkedBlock(_ node: PMNode?) -> Bool {
        guard let node, let markedBlock else { return false }
        func rest(_ node: PMNode) -> PMNode {
            PMNode(type: node.type, attrs: node.attrs?.filter { !markedChanges.contains($0.key) }, content: node.content, marks: node.marks,
                   text: node.text)
        }
        return rest(node) == rest(markedBlock)
    }

    private func mark(_ path: [Int]) {
        markedBlockPath = path
        markedBlock = node(at: path)
        AccessibilityNotification.Announcement(String(localized: "Block selected. Press Backspace again to delete it.")).post()
    }

    /// Every block watches the mark: set only when it changes, not on each key.
    private func unmark() {
        if markedBlockPath != nil { markedBlockPath = nil }
        markedBlock = nil
    }

    /// A tap on an image, a video or a diagram selects it, as the web's editor does: the keyboard goes, and the block
    /// shows the mark's frame and its menu (`BlockMenu`). The menu follows the block for VoiceOver, but in a table, which
    /// shows it over itself, the table.
    func selectBlock(_ path: [Int]) {
        guard isEditable, !extendsBlockRangeByVoiceOver(to: path) else { return }
        deactivate()
        endBlockRange()
        guard markedBlockPath != path else { return }
        markedBlockPath = path
        markedBlock = node(at: path)
        if document.ancestorPath(of: path, types: ["table"]) != nil {
            AccessibilityNotification.Announcement(String(localized: "Block selected. Its menu follows the table.")).post()
        }
    }

    /// A tap on the page's empty space takes the selection away, and its menu.
    func deselectBlock() {
        unmark()
        endBlockRange()
    }

    // MARK: - Several blocks

    /// A selection over several blocks (`PageSelectionView`); with VoiceOver one of whole blocks (`BlockRangeBar`).
    private(set) var blockRange: BlockRange? {
        didSet {
            if selectsBlocks != (blockRange != nil) {
                selectsBlocks = blockRange != nil
                selectionView?.selectionBeganOrEnded()
            }
            if blockRange != oldValue {
                selectionView?.redraw()
                readSelectionState()
            }
        }
    }
    /// There is one. Changes only when it starts or ends, so the page can watch it (not `blockRange`).
    private(set) var selectsBlocks = false
    /// VoiceOver reads the page block by block and selects so: the view with the handles would lie over them.
    var selectsWholeBlocks: Bool { PageEditor.editsInBlock(voiceOver: UIAccessibility.isVoiceOverRunning) }
    @ObservationIgnored weak var selectionView: PageSelectionView?
    /// Where the blocks lie on the page (`documentSpace`), by path: they say so only while `blockRange` is set.
    @ObservationIgnored var blockFrames: [[Int]: CGRect] = [:]
    @ObservationIgnored private(set) lazy var blockRangeDrag = BlockRangeDrag(model: self)
    /// An edit of the selection is under way, which says itself what is selected then: a document event meanwhile doesn't
    /// move the selection.
    @ObservationIgnored private var editsBlockRange = false
    @ObservationIgnored private var blockRangeEdit: Task<Void, Never>?
    /// What is typed takes the selection's place: the keyboard goes on to the block it is then in.
    @ObservationIgnored private(set) var replacesSelection = false
    /// What the selection's toolbar shows (`SelectionToolbar`).
    private(set) var selectionState: RangeState?
    @ObservationIgnored private var selectionStateTask: Task<Void, Never>?

    /// Selects from one place in the text being edited to another, in its text view's count, on into other blocks; the
    /// whole block without them.
    func startBlockRange(from anchor: Int? = nil, to head: Int? = nil) {
        guard let active else { return }
        session.commitPendingNow()
        let whole = selectsWholeBlocks
        blockRange = BlockRange(in: document, from: .init(ref: active.ref, offset: whole ? nil : contentOffset(at: anchor ?? 0)),
                                to: .init(ref: active.ref, offset: whole ? nil : contentOffset(at: head ?? .max)))
    }

    /// The finger that selected on from the block being edited is up: from now on the page has the selection, its handles
    /// and the keyboard, and the block's editor goes.
    func selectionTakesOver() {
        selectionView?.takeFocus()
        deactivate()
        selectionView?.showMenu()
    }

    /// The engine's offset (`EngineCursor`) for a place in the active block's text view; `editorOffset` is the way back.
    private func contentOffset(at location: Int) -> Int {
        let text = active?.type == "codeBlock" ? AttributedString(activeCode) : activeText
        let string = String(text.characters)
        let count = string.distance(from: string.startIndex, to: String.Index(utf16Offset: min(location, string.utf16.count), in: string))
        let before = AttributedString(text[..<text.characters.index(text.startIndex, offsetBy: count)])
        if active?.type == "codeBlock" { return String(before.characters).utf16.count }
        return PMNode(type: "paragraph", content: Self.inlines(from: before, base: activeFont)).contentUnits.count
    }

    func selectBlocks(from anchor: BlockRange.End, to head: BlockRange.End) {
        guard let range = BlockRange(in: document, from: anchor, to: head) else { return }
        blockRange = range
    }

    /// A long press on the text of a page that isn't edited selects the word there.
    func selectWord(in ref: NodeRef, at point: CGPoint) {
        guard blockRange == nil, let node = node(at: ref.path) else { return }
        blockRange = BlockRange(in: document, from: .init(ref: ref, offset: 0), to: .init(ref: ref, offset: node.contentUnits.count))
        selectionView?.takeFocus()
        selectionView?.select(wordAt: point)
    }

    /// VoiceOver activates a block while others are selected: the selection reaches up to it.
    private func extendsBlockRangeByVoiceOver(to path: [Int]) -> Bool {
        guard selectsWholeBlocks, let blockRange, active == nil else { return false }
        if let node = node(at: path) { selectBlocks(from: blockRange.anchor, to: .init(ref: NodeRef(path: path, node: node), offset: nil)) }
        return true
    }

    /// As text selected in a block, the selection stays; VoiceOver's, which has a bar of its own, ends.
    func copyBlockRange() {
        // From a line's end to the next one's start there is nothing to copy: what was copied before stays.
        guard let blockRange, !blockRange.nodes.isEmpty else { return }
        BlockClipboard.copy(blockRange.nodes, asText: blockRange.isTextOfOneBlock, from: dependencies.serverURL)
        guard selectsWholeBlocks else { return }
        endBlockRange()
        notice = String(localized: "Copied")
    }

    /// Every block watches the selection: set only when there is one.
    private func endBlockRange() {
        guard blockRange != nil else { return }
        blockRange = nil
        blockFrames = [:]
    }

    /// A tap into the page while blocks are selected: the cursor goes there, and to a block without text none.
    func leaveSelection(to end: BlockRange.End) {
        guard blockRange != nil else { return }
        endBlockRange()
        if let node = node(at: end.ref.path), let offset = end.offset {
            activate(end.ref, node: node, cursor: .offset(Self.editorOffset(in: node, at: offset)))
        }
    }

    /// Deletes the selection, as Backspace does, and puts `key` where it was, as the web does with what is typed or pasted.
    /// Keys typed until the editor is there wait (`HeldKeys`).
    func replaceSelection(typing key: HeldKeys.Key) {
        guard isEditable else { return }
        // The text is deleted and its line being edited, but the keyboard still on its way there from the selection.
        guard blockRange != nil || replacesSelection else {
            guard active != nil, !heldKeys.take(key) else { return }
            switch key {
            case .text(let text): editorTextView?.insertText(text)
            case .delete: editorTextView?.deleteBackward()
            case .action(let action): action()
            }
            return
        }
        let isFirst = !replacesSelection
        if isFirst {
            replacesSelection = true
            typingSwitches += 1
        }
        switch key {
        case .delete where isFirst: break
        // More than a letter at once (dictated, a word the keyboard offers), which isn't held as a key.
        case .text(let text) where text.count > 1: _ = heldKeys.take(.action { [weak self] in self?.editorTextView?.insertText(text) })
        default: _ = heldKeys.take(key)
        }
        guard isFirst else { return }
        editBlockRange(.delete) { [self] result in
            switch result {
            case .done(let cursor, _):
                await focusAfterOperation(cursor)
                // The block is gone again, or holds no text.
                if active == nil { endBlockRange() }
            case .doneWithoutText: endBlockRange()
            case .refused, .unavailable: break
            }
            // No line to type in.
            if active == nil { _ = heldKeys.takeAll() }
            replacesSelection = false
            typingSwitchEnded()
        }
    }

    /// Changes the selected text's format or its blocks' kind; the selection stays on the text.
    func formatSelection(_ edit: RangeEdit) {
        guard isEditable, !replacesSelection else { return }
        editBlockRange(edit) { [self] result in
            // Left meanwhile, by a tap into the text, the selection doesn't come back.
            guard blockRange != nil, case .done(let from, let to) = result else { return }
            // A new toggle: its empty title takes the cursor.
            if from == to { return await focusAfterOperation(from) }
            guard let latest = await engine?.currentDocument(), blockRange != nil else { return }
            adopt(latest)
            guard let first = node(at: from.path), let last = node(at: to.path) else { return endBlockRange() }
            blockRange = BlockRange(in: document, from: .init(ref: NodeRef(path: from.path, node: first), offset: from.offset),
                                    to: .init(ref: NodeRef(path: to.path, node: last), offset: to.offset))
            readSelectionState()
        }
    }

    /// Makes the edit on what is selected in the engine's document as it is then, after the one under way, and hands
    /// `finish` what it came to.
    private func editBlockRange(_ edit: RangeEdit, finish: @escaping (RangeResult) async -> Void) {
        let previous = blockRangeEdit
        blockRangeEdit = Task {
            await previous?.value
            var result = RangeResult.refused
            await flush()
            var before = document
            if let engine, let current = await engine.currentDocument(), let ends = ends(in: current) {
                // Only now: until here the selection moves with a collaborator's changes.
                editsBlockRange = true
                before = document
                result = await engine.editRange(from: ends.start, to: ends.end, edit)
            }
            report(result == .refused ? .refused : result == .unavailable ? .unavailable : .applied)
            // Unchanged by the edit, but maybe by a document event meanwhile.
            if result == .refused || result == .unavailable {
                if editsBlockRange, let range = blockRange { blockRange = range.moved(to: document, from: before) }
                editsBlockRange = false
            }
            await finish(result)
            editsBlockRange = false
            if let range = blockRange { blockRange = BlockRange(in: document, from: range.anchor, to: range.head) }
        }
    }

    /// The selection's ends for the engine, in `current`, its document.
    private func ends(in current: PMNode) -> (start: RangeEnd, end: RangeEnd)? {
        guard let range = blockRange?.moved(to: current, from: document), let first = current.node(at: range.start.ref.path),
              let last = current.node(at: range.end.ref.path) else { return nil }
        return (RangeEnd(target: range.start.ref.target, offset: range.start.offset, block: first),
                RangeEnd(target: range.end.ref.target, offset: range.end.offset, block: last))
    }

    /// Once the finger rests: a handle on its way changes the selection many times a second.
    private func readSelectionState() {
        selectionStateTask?.cancel()
        guard blockRange != nil, isEditable, !selectsWholeBlocks else { return selectionState = nil }
        selectionStateTask = Task {
            try? await dependencies.clock.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let engine, let current = await engine.currentDocument(), let ends = ends(in: current) else { return }
            let state = await engine.rangeState(from: ends.start, to: ends.end)
            if !Task.isCancelled { selectionState = state }
        }
    }

    /// Offers "Comment" on the selection.
    var canCommentOnBlocks: Bool { canComment && isEditable && !editsInSheet && blockRange != nil && !selectsWholeBlocks }

    /// The selected text, which the comment sheet quotes: without the blocks that have none (`SelectionText`).
    var selectedBlocksText: String? {
        guard blockRange != nil, !selectsWholeBlocks else { return nil }
        return selectionView?.selectedText.split(separator: "\n").filter { $0 != "\u{FFFC}" }.joined(separator: "\n")
    }

    func stepHistoryInSelection(redo: Bool) {
        guard isEditable else { return }
        Task { if redo { await self.redo() } else { await undo() } }
    }

    /// The editor's keys while blocks are selected (`handleKey`). Tab does nothing, as on the web.
    func handleKeyInSelection(_ action: EditorKeyAction) {
        switch action {
        case .strikethrough: formatSelection(.toggleMark("strike"))
        case .inlineCode: formatSelection(.toggleMark("code"))
        case .highlight: formatSelection(.highlight(selectionHas("highlight") ? nil : "yellow"))
        case .link: editsLink = true
        case .turnInto(let template): formatSelection(.convert(template.rawValue))
        case .toggleDetails: formatSelection(.convert(BlockTemplate.toggle.rawValue))
        case .lineBreak: replaceSelection(typing: .action { [weak self] in self?.insertLineBreak() })
        case .indent, .outdent, .lineUp, .lineDown: break
        }
    }

    func selectionHas(_ mark: String) -> Bool { selectionState?.marks.contains { $0.type == mark } == true }

    /// Blocks copied in the app and pasted into the line being edited: in its place if it is empty, else after it; items
    /// into a list of their kind after the line's own. False in code, which takes their text.
    func pasteBlocks(_ nodes: [PMNode], from server: URL? = nil) -> Bool {
        guard let active, active.type != "codeBlock", !nodes.isEmpty else { return false }
        if refusesBlocks(nodes, from: server) { return true }
        Task {
            if nodes.count == 1, let path = enclosingItemPath(active.ref.path), let item = node(at: path),
               nodes[0].type == node(at: path.dropLast())?.type {
                await pasteItems(nodes[0].children, after: NodeRef(path: path, node: item))
            } else {
                let line = BlockPlacement.replaceOrAfter(active.ref)
                let nodes = await markingHTMLCopies(nodes)
                await insertBlocks(nodes, placement: await fits(nodes, at: line) ? line : .afterTopLevel(active.ref), focus: .after)
            }
        }
        return true
    }

    /// Against the engine's page: this copy can lag behind an earlier paste.
    private func markingHTMLCopies(_ nodes: [PMNode]) async -> [PMNode] {
        let page = await engine?.currentDocument() ?? document
        return nodes.map { $0.markingHTMLCopies(on: page) }
    }

    /// Says so if this server doesn't know one of the blocks, copied from `server`: none of them go to the page then. It
    /// knows those of its own pages, whatever version the app takes it for, and what this page holds, also once that is
    /// deleted for the paste.
    func refusesBlocks(_ nodes: [PMNode], from server: URL?) -> Bool {
        dependencies.unknownTypes.subtract(document.types)
        guard server == nil || server != dependencies.serverURL,
              nodes.contains(where: { !$0.types.isDisjoint(with: dependencies.unknownTypes) }) else { return false }
        errorMessage = String(localized: "This server's Docmost doesn't know some of the copied blocks.")
        return true
    }

    private func pasteItems(_ items: [PMNode], after item: NodeRef) async {
        let items = await markingHTMLCopies(items)
        guard let engine, let (ref, source, latest) = await currentBlock(item) else { return }
        // Pasted into a new, empty item: they take its place.
        let isEmpty = latest.children.count == 1 && latest.children[0].children.isEmpty
        if isEmpty { session.dropActive() }
        let (result, placed) = await engine.placeBlocks(items, at: ref.target, position: isEmpty ? .replace : .after, expected: isEmpty ? source : nil)
        if report(result), let placed { await focusAfterOperation(Self.sibling(of: placed, offset: items.count - 1) + [0], .end) }
    }

    @ObservationIgnored private var answersTask: Task<Void, Never>?

    /// The block types the menus put on the page.
    private static let menuBlockTypes = Set(InsertCommand.all.compactMap(\.blockType) + ["transclusionReference"]).sorted()
    /// The table commands the toolbar offers only where they apply.
    private static let tableQuestions: [TableEdit] = [
        .mergeRight, .mergeDown, .split, .moveRowUp, .moveRowDown, .moveColumnLeft, .moveColumnRight, .sort(descending: false),
    ]

    /// Asks the engine about the active block (`answers`); the newest question wins.
    private func refreshAnswers() {
        answersTask?.cancel()
        guard engine != nil, let active, isEditable else {
            answers = nil
            return
        }
        let ref = active.ref, isParagraph = active.type == "paragraph", table = activeTablePosition, inItem = active.itemPath != nil
        let top = [ref.path[0]]
        let topTarget = node(at: top).map { NodeRef(path: top, node: $0).target } ?? .path(top)
        answersTask = Task { [weak self] in
            guard let self, let engine = self.engine else { return }
            var answers = EngineAnswers(identity: ref.identity)
            let types = Self.menuBlockTypes, blocks = types.map { [PMNode(type: $0)] }
            var fitting: [Set<String>] = []
            for place in [BlockPlace(target: ref.target, position: .after), BlockPlace(target: ref.target, position: .replace),
                          BlockPlace(target: topTarget, position: .after)] {
                // Without an answer the menus offer everything, and the engine refuses what doesn't fit.
                guard let fits = await engine.fits(place, candidates: blocks), fits.count == types.count else { return }
                fitting.append(Set(zip(types, fits).filter(\.1).map(\.0)))
            }
            (answers.afterBlock, answers.inPlaceOfBlock, answers.afterTopLevel) = (fitting[0], fitting[1], fitting[2])
            if isParagraph {
                var lines: [InLine] = []
                for type in ["integrationCard", "base"] {
                    for before in [false, true] {
                        for after in [false, true] { lines.append(InLine(type: type, textBefore: before, textAfter: after)) }
                    }
                }
                let text = PMNode(type: "paragraph")
                let candidates = lines.map { ($0.textBefore ? [text] : []) + [PMNode(type: $0.type)] + ($0.textAfter ? [text] : []) }
                if let fits = await engine.fits(BlockPlace(target: ref.target, position: .replace), candidates: candidates) {
                    answers.inLine = Set(zip(lines, fits).filter(\.1).map(\.0))
                }
            }
            if let table, let apply = await engine.tableCommandsThatApply(ref.target, cell: [table.row, table.column],
                                                                         commands: Self.tableQuestions.map(\.engineCommand)) {
                answers.tableCommands = Set(zip(Self.tableQuestions, apply).filter(\.1).compactMap { $0.0.engineCommand["name"]?.stringValue })
            }
            answers.backspace = await engine.backspacePlans(ref.target)
            answers.conversions = await engine.conversions(ref.target)
            if inItem { answers.itemLevels = await engine.itemLevels(ref.target) }
            guard !Task.isCancelled, self.active?.ref.identity == ref.identity else { return }
            self.answers = answers
        }
    }

    /// The answers if they are for the active block.
    private var activeAnswers: EngineAnswers? {
        guard let active, let answers, answers.identity == active.ref.identity else { return nil }
        return answers
    }

    // MARK: - Insert ("/" and "+")

    /// Where the active block sits: decides which commands fit and where new blocks go.
    enum InsertLocation: Equatable {
        case topLevel
        /// In a list item (its first paragraph must stay a paragraph).
        case listItem
        case tableCell
        /// Footnote text (only paragraphs are allowed there).
        case footnote
        /// Title line of a toggle block.
        case summary
        /// In a callout, quote, toggle block, column or synced block: new blocks go inside it.
        case container
    }

    func insertLocation(of active: Active) -> InsertLocation {
        if active.ref.isTopLevel { return .topLevel }
        if active.type == "detailsSummary" { return .summary }
        let ancestors = document.ancestorTypes(of: active.ref.path)
        if ancestors.contains("footnotes") { return .footnote }
        if active.itemPath != nil { return .listItem }
        if ancestors.contains("tableCell") || ancestors.contains("tableHeader") { return .tableCell }
        return .container
    }

    /// Commands that fit at the active block's position; all of them without an active block (floating "+").
    func availableCommands() -> [InsertCommand] {
        var commands = InsertCommand.all
        if !CameraPicker.isAvailable { commands.removeAll { $0 == .camera } }
        if SyncedBlockClipboard.hasAppContent, let index = commands.firstIndex(of: .syncedBlock) {
            commands.insert(.pasteSyncedBlock, at: index + 1)
        }
        if !dependencies.hasDocmost097Features { commands.removeAll { $0 == .tabs } }
        guard let active else { return commands }
        if active.type == "codeBlock" { commands.removeAll { $0.isInline } }
        let location = insertLocation(of: active)
        if location == .footnote {
            return commands.filter { $0.isInline && $0 != .footnote }
        }
        let inPlace = location == .topLevel || location == .container
        // Blocks only where the engine says they fit, where `perform` puts them; all of them until it answered.
        if let answers = activeAnswers, let here = fittingAtLine {
            let fitting = if slashQuery != nil, inPlace { here }
                else if slashQuery != nil, location == .tableCell { here.union(answers.afterTopLevel) }
                else { answers.afterTopLevel }
            commands.removeAll { command in command.blockType.map { !fitting.contains($0) } ?? false }
        }
        // Columns hold columns, but the app puts none into a column.
        if inPlace, slashQuery != nil, document.ancestorTypes(of: active.ref.path).contains("columns") {
            commands.removeAll { if case .columns = $0 { true } else { false } }
        }
        return commands
    }

    /// The block types that "/" can put at the active line, as the engine says: in its place or after it. Nil until it
    /// answered.
    private var fittingAtLine: Set<String>? {
        activeAnswers.map { lineIsEmptyButForTheQuery ? $0.inPlaceOfBlock : $0.afterBlock }
    }

    /// The active line holds only the "/query": a block from the menu replaces it (`insertBlocks`).
    private var lineIsEmptyButForTheQuery: Bool {
        guard active?.type == "paragraph", let slashQuery else { return false }
        return activeText.characters.count == slashQuery.count + 1
    }

    /// Commands of the open menu; for the slash menu, filtered by the query.
    var insertMatches: [InsertCommand] {
        guard showsInsertMenu else { return [] }
        let available = availableCommands()
        guard let slashQuery else { return available }
        return InsertCommand.filtered(available, query: slashQuery)
    }

    /// Database and kanban board need the `bases` license feature; without it they are grayed out (web parity).
    func isEnabled(_ command: InsertCommand) -> Bool {
        switch command {
        case .base, .kanban: dependencies.canCreateBases && dependencies.createBase != nil
        default: true
        }
    }

    func togglePlusMenu() {
        guard active != nil, slashQuery == nil else { return }
        showsPlusMenu.toggle()
    }

    private func updateSlashQuery() {
        let found = currentSlash()
        if slashQuery != found?.query { slashQuery = found?.query }
        slashOffset = found?.offset
        if found != nil, showsPlusMenu { showsPlusMenu = false }
    }

    private func currentSlash() -> (query: String, offset: Int)? {
        guard let active, active.type != "codeBlock",
              case .insertionPoint(let cursor) = activeSelection.indices(in: activeText)
        else { return nil }
        return TriggerParser.slash(in: activeText, cursor: cursor)
    }

    /// Removes "/query" from the active text and returns the offset where it was.
    private func removeSlashQuery() -> Int {
        guard let offset = slashOffset, let query = slashQuery else { return cursorOffset() }
        let characters = activeText.characters
        let length = query.count + 1
        guard offset + length <= characters.count else { return cursorOffset() }
        let start = characters.index(activeText.startIndex, offsetBy: offset)
        let end = characters.index(start, offsetBy: length)
        guard String(activeText[start..<end].characters) == "/" + query else { return cursorOffset() }
        activeText.removeSubrange(start..<end)
        activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.startIndex, offsetBy: offset))
        // Saved like typing: typing usually saved the query, which commands that only end editing (media) would keep.
        session.scheduleCommit()
        return offset
    }

    /// Cursor offset in the active text, in characters.
    private func cursorOffset() -> Int {
        activeText.characters.distance(from: activeText.startIndex, to: insertionIndex())
    }

    /// Runs a menu item. From "/", block types convert the block where allowed and new blocks go `.replaceOrAfter` at
    /// top level, in containers and in a table cell that holds them; otherwise (and from "+") `.afterTopLevel`.
    func perform(_ command: InsertCommand) {
        guard isEnabled(command) else { return }
        guard let active else {
            performAtEnd(command)
            return
        }
        let fromSlash = slashQuery != nil
        let location = insertLocation(of: active)
        // A cell holds no divider, no columns and no table: they go below the table. So do columns, tabs and a table from a
        // callout in a cell, which would hold them: the bar has one table's actions, and the app puts no columns in a column.
        let fits = switch location {
        case .topLevel, .container: true
        case .tableCell: command.blockType.map { fittingAtLine?.contains($0) == true && !["table", "columns", "tabs"].contains($0) } ?? false
        default: false
        }
        let offset = fromSlash ? removeSlashQuery() : cursorOffset()
        slashQuery = nil
        slashOffset = nil
        showsPlusMenu = false
        if command.isInline {
            insertInline(command, at: offset)
            return
        }
        let placement: BlockPlacement = fromSlash && fits ? .replaceOrAfter(active.ref) : .afterTopLevel(active.ref)
        if let template = command.conversionTemplate {
            if fromSlash, conversionTemplates.contains(template) {
                convertActive(to: template)
            } else {
                Task { await insertTemplate(template, placement: placement) }
            }
            return
        }
        performBlock(command, placement: placement)
    }

    /// Floating "+" (no active block): blocks go to the end, inline commands into a new paragraph there.
    func performAtEnd(_ command: InsertCommand) {
        guard isEnabled(command) else { return }
        if command.isInline {
            pendingInlineCommand = command
            Task {
                await insertTemplate(.paragraph, placement: .end)
                // Taken once the new paragraph has focus; after a failed insert it must not go into a later block.
                pendingInlineCommand = nil
            }
            return
        }
        if let template = command.conversionTemplate {
            Task { await insertTemplate(template, placement: .end) }
            return
        }
        performBlock(command, placement: .end)
    }

    /// Block types the active block can be turned into in place, for "/" and the toolbar, as the engine says
    /// (`conversions` in Engine/src/conversions.ts): none for a toggle's title or a footnote's text, the list kinds in a
    /// list item (for its whole list), a heading for an item's only line (it leaves the list). Until the engine has
    /// answered, all of them but for a toggle's title or a footnote's text, so the toolbar doesn't change there under the
    /// finger, and the engine refuses what doesn't fit.
    var conversionTemplates: [BlockTemplate] {
        guard let active else { return [] }
        let all: [BlockTemplate] = [.paragraph, .heading1, .heading2, .heading3, .bulletList, .orderedList, .taskList, .quote, .callout, .toggle, .codeBlock]
        guard let kinds = activeAnswers?.conversions else {
            return [.summary, .footnote].contains(insertLocation(of: active)) ? [] : all
        }
        return all.filter { kinds.contains($0.rawValue) }
    }

    /// Turns the active block into `template` where it is (`convert`); a list kind in a list item switches the item's
    /// whole list, which is that kind already when nothing happens.
    func convertActive(to template: BlockTemplate) {
        guard let active else { return }
        if let itemPath = active.itemPath, active.ref.path.count == itemPath.count + 1,
           node(at: Array(itemPath.dropLast()))?.type == template.rawValue { return }
        Task { await convert(active.ref, to: template) }
    }

    private func performBlock(_ command: InsertCommand, placement: BlockPlacement) {
        switch command {
        case .block(.divider):
            Task { await insertBlocks([PMNode(type: "horizontalRule")], placement: placement, focus: .after) }
        case .block(.table):
            Task { await insertBlocks([BlockTemplate.table.node()], placement: placement, focus: .inside([0, 0, 0])) }
        case .pageBreak:
            Task { await insertBlocks([PMNode(type: "pageBreak")], placement: placement, focus: .after) }
        case .subpages:
            Task { await insertBlocks([PMNode(type: "subpages")], placement: placement, focus: .after) }
        case .tabs:
            Task { await insertBlocks([NodeFactory.tabs()], placement: placement, focus: .inside([0, 1, 0])) }
        case .drawio, .excalidraw:
            Task { await insertBlocks([PMNode(type: command == .drawio ? "drawio" : "excalidraw")], placement: placement, focus: .after) }
        case .mermaid:
            // Web parity: a code block with a sample; the page shows the diagram while the code isn't being edited.
            let sample = PMNode(type: "text", text: "flowchart LR\n    A --> B")
            Task { await insertBlocks([PMNode(type: "codeBlock", attrs: ["language": "mermaid"], content: [sample])], placement: placement, focus: .inside([])) }
        case .syncedBlock:
            Task { await insertBlocks([PMNode(type: "transclusionSource", content: [PMNode(type: "paragraph")])], placement: placement, focus: .inside([0])) }
        case .columns(let count):
            Task { await insertBlocks([NodeFactory.columns(count: count)], placement: placement, focus: .inside([0, 0])) }
        case .image: requestMedia(.images, placement: placement)
        case .camera: requestMedia(.camera, placement: placement)
        case .video: requestMedia(.videos, placement: placement)
        case .audio: requestMedia(.audio, placement: placement)
        case .pdf: requestMedia(.pdf, placement: placement)
        case .attachment: requestMedia(.attachment, placement: placement)
        case .mathBlock: editorSheet = .mathBlock(.insert(placement), latex: "")
        case .embed(let provider): editorSheet = .embed(.insert(placement), provider: provider, link: "")
        case .base, .kanban: Task { await insertBase(kanban: command == .kanban, placement: placement) }
        case .pasteSyncedBlock: Task { await pasteSyncedBlock(placement: placement) }
        default: break
        }
    }

    // MARK: Inline

    private func insertInline(_ command: InsertCommand, at offset: Int) {
        switch command {
        case .date:
            // Docmost 0.98 inserts today as a date the reader sees in their language and changes with a tap.
            if dependencies.hasDocmost098Features {
                insertAtom(PMNode(type: "date", attrs: ["date": .string(CalendarDay(containing: .now).value)]), offset: offset)
            } else {
                insertIntoActiveText(AttributedString(Date.now.formatted(.dateTime.day().month(.wide).year())), offset: offset)
            }
        case .time: insertIntoActiveText(AttributedString(Date.now.formatted(.dateTime.hour().minute())), offset: offset)
        case .emoji:
            emojiTarget = .text(offset: offset)
            editsEmoji = true
        case .status: editorSheet = .status(.insert(offset: offset), text: "", color: "gray")
        case .mathInline: editorSheet = .mathInline(.insert(offset: offset), latex: "")
        case .footnote:
            let node = PMNode(type: "footnoteReference", attrs: [
                "data-id": .string(NodeFactory.newNodeId()), "referenceNumber": .string("\(footnoteNumber(at: offset))"),
            ])
            insertAtom(node, offset: offset)
        default: break
        }
    }

    /// Inserts text at a character offset of the active text, cursor after it. `plainAfter`: continue unformatted
    /// (after an atom, whose color new text would take on).
    private func insertIntoActiveText(_ run: AttributedString, offset: Int, plainAfter: Bool = false) {
        guard active != nil else { return }
        let count = activeText.characters.count
        let position = min(max(offset, 0), count)
        let index = activeText.characters.index(activeText.startIndex, offsetBy: position)
        activeText.insert(run, at: index)
        let end = activeText.characters.index(activeText.startIndex, offsetBy: min(position + run.characters.count, activeText.characters.count))
        activeSelection = AttributedTextSelection(insertionPoint: end, typingAttributes: plainAfter ? AttributeContainer() : nil)
        session.scheduleCommit(debounce: .zero)
    }

    /// Inserts an inline atom (status, math, footnote reference) into the active text.
    func insertAtom(_ node: PMNode, offset: Int) {
        insertIntoActiveText(Self.editorText(from: [node]), offset: offset, plainAfter: true)
    }

    // MARK: Integration links (Docmost 0.97)

    /// A tapped integration mention while editing: the page offers to open it or show it otherwise.
    struct MentionTarget: Identifiable, Equatable {
        let ref: NodeRef
        let index: Int
        let url: String
        let provider: String
        /// As the engine said when the mention was tapped (`canShowAsCard`).
        var canShowAsCard = false
        var id: String { "\(ref.identity)/\(index)" }
        /// Whether `node`, the mention at its index by now, is this one: one put before it since links elsewhere.
        func isMeant(_ node: PMNode) -> Bool { node.string("url") == url }
        /// What "Open Link" opens in the in-app browser: web addresses only, as the web treats a mention with another
        /// address as one without a link (Safari's view throws, ending the app, on any other).
        var webURL: URL? {
            URL(string: url).flatMap { ContentLinkRouter.opening(for: $0) == .browser ? $0 : nil }
        }
    }

    var mentionActions: MentionTarget?

    enum IntegrationDisplay {
        case card, mention, link
    }

    /// Shows an integration card as a mention or a link, in a paragraph of its own.
    func showIntegrationCard(_ ref: NodeRef, as display: IntegrationDisplay) async {
        guard display != .card, let (_, card) = document.locate(ref) else { return }
        let url = card.string("url") ?? "", provider = card.string("provider") ?? ""
        let inline = display == .mention ? NodeFactory.integrationMention(url: url, provider: provider) : NodeFactory.integrationLinkText(url: url, provider: provider)
        await replace(ref, withNodes: [PMNode(type: "paragraph", content: [inline])])
    }

    /// Shows a mention as a link in its place, or as a card that splits its paragraph there (`blockReplacement`).
    func showMention(_ target: MentionTarget, as display: IntegrationDisplay) async {
        switch display {
        case .mention:
            return
        case .link:
            await replaceAtom(ofType: "integrationMention", in: target.ref, index: target.index, if: target.isMeant,
                              with: NodeFactory.integrationLinkText(url: target.url, provider: target.provider))
        case .card:
            // From the paragraph as the engine holds it: made from this copy, the card's paragraphs dropped what a
            // collaborator typed in it within the copy's lag.
            await replace(target.ref) { cardReplacement(for: target, in: $0) }
        }
    }

    /// Whether the mention can become a card where it is, as the engine says (`fits`); its paragraph needn't be the one
    /// being edited.
    func canShowAsCard(_ target: MentionTarget) async -> Bool {
        guard let engine, let (_, paragraph) = document.locate(target.ref), let nodes = cardReplacement(for: target, in: paragraph)
        else { return false }
        return await engine.fits(BlockPlace(target: target.ref.target, position: .replace), candidates: [nodes])?.first ?? false
    }

    /// The blocks that take the place of `paragraph` when its mention shows as a card (`blockReplacement`). Nil when the
    /// mention at the target's index links elsewhere: one went in before it since.
    private func cardReplacement(for target: MentionTarget, in paragraph: PMNode) -> [PMNode]? {
        guard let position = paragraph.childPosition(ofType: "integrationMention", index: target.index),
              target.isMeant(paragraph.children[position])
        else { return nil }
        return blockReplacement(NodeFactory.integrationCard(url: target.url, provider: target.provider), paragraph: paragraph,
                                before: Array(paragraph.children[..<position]), after: Array(paragraph.children[(position + 1)...]))
    }

    /// The service of the link at `range` of the active text that the workspace can show as a card or mention: the
    /// link's own (`integrationProvider`) or its host's, if that integration is installed, as on the web.
    func integrationProvider(ofLinkIn range: Range<AttributedString.Index>) -> String? {
        guard dependencies.hasDocmost097Features, let previews = dependencies.linkPreviews, let run = activeText[range].runs.first, let url = run.link
        else { return nil }
        let provider = run.docmost.linkProvider
            ?? IntegrationLinks.describe(url.absoluteString, unfurlHosts: previews.unfurlHosts).provider?.rawValue
        guard let provider, previews.installedTypes.contains(provider) else { return nil }
        return provider
    }

    /// Whether the link at `range` of the active text can become a card where it is.
    func canShowLinkAsCard(in range: Range<AttributedString.Index>) -> Bool {
        blockFitsInActiveLine("integrationCard", around: range)
    }

    /// Shows the link at `range` of the active text as a mention or a card, as the web's "Display as" does.
    func showLink(in range: Range<AttributedString.Index>, provider: String, as display: IntegrationDisplay) {
        guard let url = activeText[range].runs.first?.link?.absoluteString else { return }
        switch display {
        case .link:
            return
        case .mention:
            let offset = activeText.characters.distance(from: activeText.startIndex, to: range.lowerBound)
            activeText.removeSubrange(range)
            let mention = NodeFactory.integrationMention(url: url, provider: provider)
            insertIntoActiveText(Self.editorText(from: [mention]), offset: offset, plainAfter: true)
        case .card:
            placeBlockInActiveText(NodeFactory.integrationCard(url: url, provider: provider), replacing: range)
        }
    }

    // MARK: Blocks in a paragraph (cards, inline databases)

    /// The blocks that take a paragraph's place when a card or inline database goes into it, as on the web: the text
    /// before (without its trailing spaces), the block, the text after (without its leading spaces), each part only if
    /// it isn't empty. Nil outside a paragraph. Whether they fit there is the engine's to say, as the web asks its schema
    /// (`getBlockPlacement`): not in table cells, synced blocks and footnotes, nor in place of a list item's first line.
    private func blockReplacement(_ block: PMNode, paragraph: PMNode, before: [PMNode], after: [PMNode]) -> [PMNode]? {
        guard paragraph.type == "paragraph" else { return nil }
        let before = Self.trimmingSpaces(before, atEnd: true), after = Self.trimmingSpaces(after, atEnd: false)
        return (before.isEmpty ? [] : [PMNode(type: "paragraph", attrs: paragraph.attrs, content: before)]) + [block]
            + (after.isEmpty ? [] : [PMNode(type: "paragraph", attrs: paragraph.attrs, content: after)])
    }

    /// Whether a card or inline database of `type` fits in place of the active line, with its text before and after
    /// `range` (`answers`).
    private func blockFitsInActiveLine(_ type: String, around range: Range<AttributedString.Index>) -> Bool {
        guard let answers = activeAnswers else { return false }
        let (before, after) = activeInlines(around: range)
        return answers.inLine.contains(InLine(type: type, textBefore: !Self.trimmingSpaces(before, atEnd: true).isEmpty,
                                              textAfter: !Self.trimmingSpaces(after, atEnd: false).isEmpty))
    }

    /// Inline nodes without the spaces at one end (text nodes only, as the web trims them).
    private static func trimmingSpaces(_ inlines: [PMNode], atEnd: Bool) -> [PMNode] {
        var inlines = inlines
        while let index = atEnd ? inlines.indices.last : inlines.indices.first, inlines[index].type == "text" {
            let text = inlines[index].text ?? ""
            let trimmed = atEnd ? String(text.reversed().drop(while: \.isWhitespace).reversed()) : String(text.drop(while: \.isWhitespace))
            if !trimmed.isEmpty {
                inlines[index] = PMNode(type: "text", marks: inlines[index].marks, text: trimmed)
                break
            }
            inlines.remove(at: index)
        }
        return inlines
    }

    /// The active text's inline nodes before and after `range`.
    private func activeInlines(around range: Range<AttributedString.Index>) -> (before: [PMNode], after: [PMNode]) {
        (Self.inlines(from: AttributedString(activeText[activeText.startIndex..<range.lowerBound]), base: activeFont),
         Self.inlines(from: AttributedString(activeText[range.upperBound..<activeText.endIndex]), base: activeFont))
    }

    /// Whether a card or inline database of `type` can take the place of `length` characters at the active text's
    /// `offset`.
    private func blockFits(_ type: String, replacing offset: Int, length: Int = 0) -> Bool {
        guard offset >= 0, offset + length <= activeText.characters.count else { return false }
        let start = activeText.characters.index(activeText.startIndex, offsetBy: offset)
        return blockFitsInActiveLine(type, around: start..<activeText.characters.index(start, offsetBy: length))
    }

    /// Puts a card or inline database in place of `range` of the active text (an empty range: at the cursor), splitting
    /// the paragraph there (`blockReplacement`). The cursor goes to the text after it: the paragraph's rest, else the
    /// next text block, else a new paragraph if nothing follows (as after inserting other blocks).
    @discardableResult
    private func placeBlockInActiveText(_ block: PMNode, replacing range: Range<AttributedString.Index>) -> Bool {
        guard let engine, let active, let line = session.currentNode(), let (path, paragraph) = document.locate(active.ref)
        else { return false }
        let (before, after) = activeInlines(around: range)
        // Asked before the active line's input goes into the new blocks: refused there, it would be lost.
        guard blockFitsInActiveLine(block.type, around: range),
              var nodes = blockReplacement(block, paragraph: line, before: before, after: after),
              let blockOffset = nodes.firstIndex(of: block)
        else { return false }
        let parentPath = Array(path.dropLast()), index = path[path.count - 1]
        // The cursor's block, counted from the first new one where the engine put it (`placeBlocks`).
        var focus: Int? = blockOffset + 1
        if nodes.last == block {
            let siblings = parentPath.isEmpty ? document.children : node(at: parentPath)?.children ?? []
            if siblings.indices.contains(index + 1), siblings[index + 1].type != "footnotes" {
                if !PMNode.editableTextTypes.contains(siblings[index + 1].type) { focus = nil }
            } else {
                nodes.append(PMNode(type: "paragraph"))
            }
        }
        slashQuery = nil
        showsPlusMenu = false
        let ref = active.ref, target = NodeRef(path: path, node: paragraph).target
        Task {
            // The line's input goes in first, with its base, so the engine keeps a collaborator's words in it. The new
            // blocks then take the line's place only while it is what they were made from (`expected`): written over it
            // unchecked, they dropped what a collaborator typed there within this copy's lag. Refused, the line stays as
            // the engine holds it, the input in it.
            await flush()
            guard self.active?.ref.identity == ref.identity, session.overrides[ref.identity] == nil else { return }
            let expected = session.base ?? line
            // The new blocks hold the active text.
            session.dropActive()
            let (applied, placed) = await engine.placeBlocks(nodes, at: target, position: .replace, expected: expected)
            if report(applied), let focus, let placed {
                await focusAfterOperation(Self.sibling(of: placed, offset: focus), .start)
            }
        }
        return true
    }

    // MARK: Pasted links

    /// A pasted link the page asks about, where the web's paste menu offers a choice (Docmost 0.97): a link of an
    /// installed integration (card, mention or the link itself) or a link to a database page (its mention or an inline
    /// database). The paste is in already (`text` at `offset`: the link, or the page's mention); a choice replaces it.
    struct PastedLink: Identifiable, Equatable {
        let url: URL
        let provider: IntegrationLinks.Provider?
        /// The database page the link points to.
        let base: LinkedPage?
        /// A card or inline database can take the paste's place (`blockReplacement`).
        let allowsBlock: Bool
        let ref: NodeRef
        let offset: Int
        /// What the paste put in, to find it again.
        let text: String
        var id: String { url.absoluteString }
    }

    /// A page of this server a pasted link points to, for its mention.
    struct LinkedPage: Equatable {
        let id: String
        let slugId: String?
        let title: String
        let anchor: String?
    }

    enum PasteChoice {
        case card, mention, link, embeddedBase
    }

    /// Asked by the page while set (`finishPastedLink`).
    private(set) var pastedLink: PastedLink?

    /// The paste proxy's question for clipboard text that is a single web link: true if the page inserts it itself, as
    /// the web does, false for a plain paste. Over selected text the link goes onto that text (inline code, which takes
    /// none, is replaced by a plain paste). Otherwise the link goes in as a link at once; then a link of an installed
    /// integration (Docmost 0.97, in a paragraph) asks how to show it, and a link to a page of this server becomes a
    /// mention of the page once found (a database page then offers to embed it, on 0.97). The paste always changes the
    /// text right away: text changed only after a paste that inserted nothing left the editor's text view sending typed
    /// characters nowhere.
    func pasteLink(_ text: String) -> Bool {
        if pasteLinesIntoTitle(text) { return true }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let active, active.type != "codeBlock", !selectsOnlyCode, !trimmed.contains(where: \.isWhitespace),
              let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return false }
        if linkSelection(to: url) { return true }
        let offset = cursorOffset()
        var provider: IntegrationLinks.Provider?
        if dependencies.hasDocmost097Features, active.type == "paragraph", let previews = dependencies.linkPreviews {
            provider = IntegrationLinks.provider(of: trimmed, installed: previews.installedTypes, unfurlHosts: previews.unfurlHosts)
        }
        let pasted = insertLinkText(url, provider: provider, at: offset)
        if let provider {
            pastedLink = PastedLink(url: url, provider: provider, base: nil, allowsBlock: blockFits("integrationCard", replacing: offset, length: pasted.count),
                                    ref: active.ref, offset: offset, text: pasted)
            return true
        }
        guard let serverURL = dependencies.serverURL, let lookUpPage = dependencies.lookUpPage,
              let slugId = Self.pageSlugId(of: url, serverURL: serverURL) else { return true }
        let ref = active.ref
        Task {
            // A page that can't be found (or not seen) stays a link, as on the web. So does one while a sheet holds the text:
            // the link sheet keeps its range in it.
            guard let page = await lookUpPage(slugId), self.active?.ref == ref, !self.editsInSheet,
                  let range = activeRange(offset: offset, text: pasted)
            else { return }
            let linked = LinkedPage(id: page.id, slugId: page.slugId, title: page.title ?? "", anchor: url.fragment)
            let mention = Self.editorText(from: [pageMention(linked)])
            replaceActiveText(range, with: mention)
            keyboardFollowsText()
            if dependencies.hasDocmost097Features, page.isBase == true, blockFits("base", replacing: offset, length: mention.characters.count) {
                pastedLink = PastedLink(url: url, provider: nil, base: linked, allowsBlock: true, ref: ref, offset: offset,
                                        text: String(mention.characters))
            }
        }
        return true
    }

    /// The page a link of this server points to, as the web matches it: a query such as `?commentId=` or a database
    /// entry's `?row=` doesn't count.
    private static func pageSlugId(of url: URL, serverURL: URL) -> String? {
        guard case .page(let selection, _) = LinkTarget.of(url, serverURL: serverURL) else { return nil }
        return selection.pageId
    }

    /// A mention of the page, as the web makes one from a pasted link ("Untitled" unlocalized as there).
    private func pageMention(_ page: LinkedPage) -> PMNode {
        NodeFactory.mention(entityType: "page", entityId: page.id, label: page.title.isEmpty ? "Untitled" : page.title,
                            slugId: page.slugId, creatorId: dependencies.currentUserId, anchorId: page.anchor)
    }

    /// Replaces the paste as chosen; nil (the question dismissed) keeps it.
    func finishPastedLink(_ choice: PasteChoice?) {
        guard let link = pastedLink else { return }
        pastedLink = nil
        guard let choice, active?.ref == link.ref, let range = activeRange(offset: link.offset, text: link.text) else { return }
        let url = link.url.absoluteString, provider = link.provider?.rawValue ?? ""
        switch choice {
        case .card:
            placeBlockInActiveText(NodeFactory.integrationCard(url: url, provider: provider), replacing: range)
        case .embeddedBase:
            if let base = link.base {
                placeBlockInActiveText(PMNode(type: "base", attrs: ["pageId": .string(base.id)]), replacing: range)
            }
        case .mention:
            // A database link is its mention already.
            if link.base == nil {
                replaceActiveText(range, with: Self.editorText(from: [NodeFactory.integrationMention(url: url, provider: provider)]))
            }
        case .link:
            break
        }
    }

    /// After the active text changed without the user (an answer arriving), the keyboard still works on the old text:
    /// what was typed next went nowhere until the user moved the cursor. Reloading it makes it read the text again,
    /// once the text view shows the new text (reloaded before, it read the old one again). And once more a moment
    /// later: the first reload sometimes still found the text view busy with the change, and typing stayed lost (test74,
    /// about one run in four). Key events from outside the on-screen keyboard can still go nowhere after a paste
    /// (BACKLOG).
    private func keyboardFollowsText() {
        let expected = String(activeText.characters)
        Task { @MainActor [weak self, clock = dependencies.clock] in
            for _ in 0..<20 {
                guard let view = self?.editorTextView else { return }
                if view.text == expected {
                    view.reloadInputViews()
                    try? await clock.sleep(for: .milliseconds(300))
                    // Nothing typed meanwhile: then reloading again costs nothing.
                    if view.text == expected, view === self?.editorTextView { view.reloadInputViews() }
                    return
                }
                try? await clock.sleep(for: .milliseconds(25))
            }
        }
    }

    /// The range of `text` at `offset` of the active text, if it is still there.
    private func activeRange(offset: Int, text: String) -> Range<AttributedString.Index>? {
        guard offset >= 0, offset + text.count <= activeText.characters.count else { return nil }
        let start = activeText.characters.index(activeText.startIndex, offsetBy: offset)
        let end = activeText.characters.index(start, offsetBy: text.count)
        return String(activeText[start..<end].characters) == text ? start..<end : nil
    }

    /// Replaces part of the active text, the cursor staying where it is; right after the new part, typing continues
    /// plain (not as part of an atom).
    private func replaceActiveText(_ range: Range<AttributedString.Index>, with run: AttributedString) {
        let cursorAtEnd = insertionIndex() == range.upperBound
        let start = activeText.characters.distance(from: activeText.startIndex, to: range.lowerBound)
        activeText.transform(updating: &activeSelection) { $0.replaceSubrange(range, with: run) }
        if cursorAtEnd {
            // Clamped: a run starting with a combining mark merges with the character before it, so the text can be
            // shorter than both parts.
            let end = activeText.characters.index(activeText.startIndex, offsetBy: min(start + run.characters.count, activeText.characters.count))
            activeSelection = AttributedTextSelection(insertionPoint: end, typingAttributes: AttributeContainer())
        }
        session.scheduleCommit(debounce: .zero)
    }

    /// A link pasted over selected text links that text, as on the web.
    private func linkSelection(to url: URL) -> Bool {
        guard case .ranges(let ranges) = activeSelection.indices(in: activeText) else { return false }
        let selected = ranges.ranges.filter { !$0.isEmpty }
        guard !selected.isEmpty else { return false }
        activeText.transform(updating: &activeSelection) { text in
            for range in selected { text[range].link = url }
        }
        session.scheduleCommit(debounce: .zero)
        return true
    }

    /// The link as linked text, remembering its service as the web does (`integrationProvider`); returns the text.
    @discardableResult
    private func insertLinkText(_ url: URL, provider: IntegrationLinks.Provider?, at offset: Int) -> String {
        var run = AttributedString(url.absoluteString)
        run.link = url
        if let provider { run.docmost.linkProvider = provider.rawValue }
        insertIntoActiveText(run, offset: offset, plainAfter: true)
        return url.absoluteString
    }

    /// The emoji keyboard for the callout at `path`, as the web's callout menu has its emoji picker: the emoji picked
    /// becomes the callout's icon, the keyboard's delete key takes the icon away (`finishEmoji`), as for a page's icon.
    func pickCalloutIcon(path: [Int]) {
        // Not over a keyboard already open: its pick would go here instead.
        guard isEditable, !editsEmoji else { return }
        emojiTarget = .calloutIcon(path: path)
        editsEmoji = true
    }

    /// Applies the emoji keyboard's answer: an emoji goes into the text or becomes the callout's icon, the delete key takes
    /// a callout's icon away. The editor regains focus only once that keyboard is fully gone; otherwise focus flips back
    /// and forth and editing ends.
    func finishEmoji(_ answer: EmojiAnswer) {
        guard editsEmoji else { return }
        let target = emojiTarget
        emojiTarget = nil
        editsEmoji = false
        emojiReturning = true
        switch (target, answer) {
        case (.text(let offset), .picked(let emoji)):
            insertIntoActiveText(AttributedString(emoji), offset: offset)
        case (.calloutIcon(let path), .picked), (.calloutIcon(let path), .removed):
            // The callout found by its place while the keyboard was open: written only if a callout is there still, with
            // its type, so a block moved in meanwhile doesn't get it; nothing to take away without an icon.
            guard let callout = node(at: path), callout.type == "callout" else { break }
            let icon: JSONValue = if case .picked(let emoji) = answer { .string(emoji) } else { .null }
            if icon == .null, callout.string("icon") == nil { break }
            Task { await setAttributes(of: NodeRef(path: path, node: callout), ["icon": icon]) }
        default:
            break
        }
        Task { @MainActor [weak self, clock = dependencies.clock] in
            try? await clock.sleep(for: .milliseconds(250))
            self?.emojiReturning = false
        }
    }

    /// Result of the status or math sheet: insert, replace, or (for `nil`) remove.
    func applyAtom(_ node: PMNode?, type: String, target: EditorSheet.AtomTarget) async {
        switch target {
        case .insert(let offset):
            if let node { insertAtom(node, offset: offset) }
        case .edit(let ref, let index, let atom):
            await replaceAtom(ofType: type, in: ref, index: index, if: { $0 == atom }, with: node)
        }
    }

    func atom(ofType type: String, in ref: NodeRef, index: Int) -> PMNode? {
        guard let (_, node) = document.locate(ref), let position = node.childPosition(ofType: type, index: index) else { return nil }
        return node.children[position]
    }

    /// Removes a mention (its menu's "Remove").
    func removeMention(_ target: MentionTarget) async {
        await replaceAtom(ofType: "integrationMention", in: target.ref, index: target.index, if: target.isMeant, with: nil)
    }

    /// Replaces or removes the `index`-th atom of type `type` in a (non-active) block as the engine holds it, while it is
    /// the one meant (`isMeant`). Taken by its index alone, it could be a collaborator's atom put before it while a sheet
    /// was open, and the edit overwrote theirs.
    private func replaceAtom(ofType type: String, in ref: NodeRef, index: Int, if isMeant: (PMNode) -> Bool,
                             with replacement: PMNode?) async {
        guard let engine, let block = await currentBlock(ref) else { return }
        let node = block.latest
        guard let position = node.childPosition(ofType: type, index: index), isMeant(node.children[position]) else {
            report(.refused)
            return
        }
        var children = node.children
        if let replacement { children[position] = replacement } else { children.remove(at: position) }
        let updated = PMNode(type: node.type, attrs: node.attrs, content: children.isEmpty ? nil : children)
        report(await engine.replaceBlock(block.ref.target, with: updated, base: nil, expected: block.source))
    }

    /// Number for a new footnote reference: references before it plus one (the engine renumbers afterwards).
    private func footnoteNumber(at offset: Int) -> Int {
        guard let active else { return 1 }
        var count = 0
        func walk(_ node: PMNode, path: [Int]) {
            for (index, child) in node.children.enumerated() where child.type != "footnotes" {
                if child.type == "footnoteReference" {
                    if path.precedes(active.ref.path) { count += 1 }
                } else {
                    walk(child, path: path + [index])
                }
            }
        }
        walk(document, path: [])
        let position = min(max(offset, 0), activeText.characters.count)
        let end = activeText.characters.index(activeText.startIndex, offsetBy: position)
        for run in activeText[activeText.startIndex..<end].runs {
            if let json = run.docmost.inlineNode, json.contains("\"footnoteReference\"") { count += 1 }
        }
        return count + 1
    }

    // MARK: Blocks

    /// Inserts blocks at `placement`, then moves the cursor per `focus`. Without `focus` (uploads, which finish while the
    /// user may be writing anywhere on the page), the cursor stays where it is: the blocks go after the line being edited
    /// rather than in its place, and editing ends only if they move its block where it can't be followed.
    @discardableResult
    func insertBlocks(_ nodes: [PMNode], placement: BlockPlacement, focus: InsertFocus?) async -> EngineResult {
        guard let engine else { return .unavailable }
        guard !nodes.isEmpty else { return .applied }
        // Not the footnotes, which can be at a gone block's place: nothing goes after them, and without an anchor the blocks
        // go before them.
        func block(at path: [Int]) -> NodeRef? {
            node(at: path).flatMap { $0.type == "footnotes" ? nil : NodeRef(path: path, node: $0) }
        }
        var anchor: NodeRef?
        switch placement {
        case .replaceOrAfter(let ref):
            // Its line gone meanwhile (an upload's): beside the block it was in, as `.afterTopLevel`, not at the page's end.
            anchor = block(at: document.locate(ref)?.path ?? topLevelPath(of: ref))
        case .afterTopLevel(let ref):
            anchor = block(at: topLevelPath(of: ref))
        case .end:
            // The empty paragraph the editor keeps at the end becomes the new paragraph; other blocks go before it.
            // Never replaced: this copy can lag behind the engine, and a collaborator may just have typed there.
            anchor = contentBlocks.last.flatMap { last in
                last.node.type == "paragraph" && last.node.children.isEmpty && active?.ref != last.ref ? last.ref : nil
            }
            if let last = anchor, nodes == [PMNode(type: "paragraph")] {
                // Where the engine has it: a collaborator's blocks above move it. Removed by one meanwhile, a new paragraph
                // goes in at the end; focusing nothing, an inline command waiting for it went nowhere.
                if let (path, _) = await engine.currentDocument()?.locate(last) {
                    await focusAfterOperation(path, .end)
                    return .applied
                }
                anchor = nil
            }
        }
        let before = placement == .end
        var replace = false
        var replacedBlock: PMNode?
        // Without `focus`, not the line being edited: the user went back into it to write there.
        if !before, let candidate = anchor, focus != nil || active?.ref.identity != candidate.identity,
           let latest = latestNode(at: candidate.path), latest.type == "paragraph", latest.children.isEmpty {
            // Replaced only if empty in the engine too: a collaborator may just have typed there. And only by what fits
            // there: a list item begins with a paragraph, and refused a picture in its place.
            guard let block = await currentBlock(candidate) else { return .refused }
            if block.latest.type == "paragraph", block.latest.children.isEmpty,
               await engine.fits(BlockPlace(target: block.ref.target, position: .replace), candidates: [nodes])?.first != false {
                replace = true
                replacedBlock = block.source
                anchor = block.ref
            }
        }
        let next: PMNode?
        if let anchor {
            let index = anchor.path[anchor.path.count - 1]
            let parentPath = Array(anchor.path.dropLast())
            let siblings = parentPath.isEmpty ? document.children : node(at: parentPath)?.children ?? []
            let nextIndex = before ? index : index + 1
            next = siblings.indices.contains(nextIndex) ? siblings[nextIndex] : nil
        } else {
            next = nil
        }
        var blocks = nodes
        // Where the cursor goes, from the first new block where the engine put it (`placeBlocks`): into it, or into the
        // block after the new ones.
        var focusTarget: (path: ([Int]) -> [Int], cursor: CursorRequest)?
        // A text block inside the first new block is found by the engine, as it is afterwards (`placeBlocks`): a list
        // put next to one of its kind joins it, and its first line is no longer at the new block's path.
        var inside: [Int]?
        // A list that joined the one before it is at an item's path there: counted from that list.
        let depth = anchor?.path.count ?? 1
        let afterThem = { (first: [Int]) in Self.sibling(of: Array(first.prefix(depth)), offset: nodes.count) }
        switch focus {
        case .inside(let relative):
            inside = relative
            focusTarget = ({ $0 }, .end)
        case .after:
            if let next, next.type != "footnotes" {
                if PMNode.editableTextTypes.contains(next.type) { focusTarget = (afterThem, .start) }
            } else {
                blocks.append(PMNode(type: "paragraph"))
                focusTarget = (afterThem, .start)
            }
        case nil:
            break
        }
        if let active {
            if replace, active.ref.identity == anchor?.identity {
                // The block goes away: stop writing its input.
                session.dropActive()
                slashQuery = nil
                showsPlusMenu = false
            } else {
                // Where the new blocks go; without an anchor, at the end before the footnotes.
                let start = anchor.map { replace || before ? $0.path : Self.sibling(of: $0.path, offset: 1) } ?? [contentBlocks.count]
                await endEditingOfMovedBlock(insertingAt: start)
                // Otherwise the editor stays without `focus`; with one, until the new block takes focus (the keyboard
                // stays up), unless the cursor has nowhere to go.
                if focus != nil, focusTarget == nil { deactivate() }
            }
        }
        let position: BlockPlace.Position = replace ? .replace : before && anchor != nil ? .before : .after
        let (applied, placed) = await engine.placeBlocks(blocks, at: anchor?.target, position: position, expected: replacedBlock, inside: inside)
        if report(applied), let focusTarget, let placed {
            await focusAfterOperation(focusTarget.path(placed), focusTarget.cursor)
        }
        return applied
    }

    /// The path `offset` siblings after `path`.
    private static func sibling(of path: [Int], offset: Int) -> [Int] {
        var path = path
        path[path.count - 1] += offset
        return path
    }

    /// Ends the editing of a block that blocks going in at `path` move where it can't be followed (`staysEditable`).
    /// Its save goes by path then, so it is written before they go in, while the path still names it: one started by
    /// `deactivate` would arrive after them. Inserts are held through an upload or the server's creation of a database
    /// while the user writes anywhere on the page, and a block tapped while the save went is checked the same way.
    private func endEditingOfMovedBlock(insertingAt path: [Int]) async {
        while let active, !staysEditable(active, insertingAt: path) {
            await flush()
            if self.active?.ref.identity == active.ref.identity {
                deactivate()
                return
            }
        }
    }

    /// Whether the block being edited can stay so while blocks go in at `path`: it lies before them, or it has an id no
    /// other block shares, by which `followMovedBlocks` finds it where they push it. A block without one (code, toggle
    /// title) would keep its old path, which names another block then.
    private func staysEditable(_ active: Active, insertingAt path: [Int]) -> Bool {
        if active.ref.path.precedes(path) { return true }
        guard let id = active.ref.id else { return false }
        return document.paths(where: { $0.string("id") == id }, limit: 2).count == 1
    }

    /// Path of the top-level block that holds `ref` now, found by its id: a placement is held through an upload, a sheet
    /// or the server's answer, while blocks added or removed above shift its path. By the old one, the new blocks went
    /// beside another block or took the place of an empty line there. A block without an id (a toggle title, a code
    /// block), or one gone by then, goes by the path it had.
    private func topLevelPath(of ref: NodeRef) -> [Int] {
        [document.locate(ref)?.path.first ?? ref.path[0]]
    }

    /// Whether `nodes` fit where `insertBlocks` puts them (in place of an empty line, or after a block), as the engine
    /// says.
    private func fits(_ nodes: [PMNode], at placement: BlockPlacement) async -> Bool {
        guard let engine else { return false }
        let place: BlockPlace
        switch placement {
        case .replaceOrAfter(let ref):
            guard let (path, node) = document.locate(ref) else { return false }
            let empty = node.type == "paragraph" && node.children.isEmpty
            place = BlockPlace(target: NodeRef(path: path, node: node).target, position: empty ? .replace : .after)
        case .afterTopLevel(let ref):
            let top = topLevelPath(of: ref)
            place = BlockPlace(target: node(at: top).map { NodeRef(path: top, node: $0).target } ?? .path(top), position: .after)
        case .end:
            place = BlockPlace(target: nil, position: .after)
        }
        return await engine.fits(place, candidates: [nodes])?.first ?? false
    }

    /// Inserts an empty `template` block and puts the cursor in its first text.
    func insertTemplate(_ template: BlockTemplate, placement: BlockPlacement) async {
        await insertBlocks([template.node()], placement: placement, focus: template.firstTextPath.map { .inside($0) } ?? .after)
    }

    /// Whether what `sheet` writes can go in now: the engine takes it, and the line being edited, or what the sheet changes,
    /// is still there.
    func takes(_ sheet: EditorSheet) -> Bool {
        guard isEditable else { return false }
        switch sheet {
        case .status(.insert, _, _), .mathInline(.insert, _), .date(.insert, _):
            return active != nil
        case .status(.edit(let ref, let index, let atom), _, _), .mathInline(.edit(let ref, let index, let atom), _),
             .date(.edit(let ref, let index, let atom), _):
            return self.atom(ofType: atom.type, in: ref, index: index) == atom
        case .mathBlock(.insert, _), .embed(.insert, _, _):
            return true
        case .mathBlock(.edit(let ref, let was), _), .embed(.edit(let ref, let was), _, _):
            return place(of: was, from: ref) != nil
        }
    }

    /// Result of the math block sheet: insert, change, or (for `nil`) delete.
    func applyMathBlock(_ latex: String?, slot: EditorSheet.BlockSlot) {
        switch slot {
        case .insert(let placement):
            guard let latex, !latex.isEmpty else { return }
            blockAfterSheet = (PMNode(type: "mathBlock", attrs: ["text": .string(latex)]), placement)
        case .edit(let ref, let was):
            guard let ref = place(of: was, from: ref) else {
                report(.refused)
                return
            }
            Task { if let latex { await setAttributes(of: ref, ["text": .string(latex)]) } else { await delete(ref) } }
        }
    }

    /// The math block sheet's "Duplicate Equation".
    func duplicateMathBlock(_ ref: NodeRef, was: PMNode) {
        guard let ref = place(of: was, from: ref) else {
            report(.refused)
            return
        }
        Task { await duplicate(ref) }
    }

    /// Where a sheet's block is now: at its place while it is there unchanged, otherwise the one block like it, as an image
    /// to replace is found (`replacedPath`); nil where there is none or several. Formulas and embeds have no id, the engine
    /// finds them by path and type: a block a collaborator put above meanwhile moves another one there.
    private func place(of was: PMNode, from ref: NodeRef) -> NodeRef? {
        if node(at: ref.path) == was { return ref }
        let alike = document.paths { $0 == was }
        return alike.count == 1 ? NodeRef(path: alike[0], node: was) : nil
    }

    /// Result of the embed sheet: a new embed as in the web client (`setEmbed`) or a changed link.
    func applyEmbed(provider: EmbedProvider, link: String, slot: EditorSheet.BlockSlot) {
        switch slot {
        case .insert(let placement):
            let node = PMNode(type: "embed", attrs: [
                "src": .string(link), "provider": .string(provider.rawValue), "align": "center", "width": 800, "height": 600,
            ])
            blockAfterSheet = (node, placement)
        case .edit(let ref, let was):
            guard let ref = place(of: was, from: ref) else {
                report(.refused)
                return
            }
            Task { await setAttributes(of: ref, ["src": .string(link)]) }
        }
    }

    /// The editor sheet closed (applied, canceled or swiped down): a block from it goes in now.
    func editorSheetDismissed() {
        guard let block = blockAfterSheet else { return }
        blockAfterSheet = nil
        Task {
            // Also where the engine ended while the sheet closed, which says nothing by itself.
            if await !insertBlocks([block.node], placement: block.placement, focus: .after).isApplied { report(.refused) }
        }
    }

    /// Creates a database (base) or kanban board as a subpage, like the web client, and embeds it.
    private func insertBase(kanban: Bool, placement: BlockPlacement) async {
        guard let createBase = dependencies.createBase else { return }
        // Asked first: its page is created on the server before the block goes in, and stayed there when the block
        // didn't fit (in a synced block).
        guard await fits([PMNode(type: "base")], at: placement) else {
            notice = String(localized: "This can't be placed there.")
            return
        }
        isCreatingBase = true
        defer { isCreatingBase = false }
        do {
            let pageId = try await createBase(kanban ? "kanban" : nil)
            await insertBlocks([PMNode(type: "base", attrs: ["pageId": .string(pageId)])], placement: placement, focus: .after)
        } catch {
            notice = String(localized: "The database could not be created: \(error.userMessage)")
        }
    }

    // MARK: Media

    /// Picks media (photo library, camera, Files app); after uploading, the files go to `placement`.
    func requestMedia(_ action: PendingMediaAction, placement: BlockPlacement) {
        if active != nil { deactivate() }
        mediaPlacement = placement
        pendingMedia = MediaRequest(action: action)
    }

    /// Picks a photo for "Replace" in an image's menu (`BlockMenu`); once uploaded, it takes the image's place.
    func requestImageReplacement(of ref: NodeRef) {
        guard let image = node(at: ref.path) else { return }
        if active != nil { deactivate() }
        pendingMedia = MediaRequest(action: .images, replacing: ImageReplacement(path: ref.path, image: image))
    }

    /// Takes the request's placement and kind once its picker has closed: a second media command during the upload
    /// then gets its own instead of taking over (and clearing) this one.
    func takeMediaTarget() -> MediaTarget {
        defer { cancelMedia() }
        return MediaTarget(placement: mediaPlacement ?? .end, asAttachment: pendingMedia?.action == .attachment, replacing: pendingMedia?.replacing)
    }

    /// Prepares, uploads and removes the files one at a time, so a large video isn't staged beside all the others, and
    /// inserts them together at `target`; `file` stages the one at an index in the server's folder (`UploadFile`). Run
    /// here, not in the page's view: uploads outlive the page by design (`leave`), and their errors went to a toast that
    /// closed with it. They go to the whole app now, as does an upload the page can no longer take (it went to the trash
    /// or became a database meanwhile, its engine ended). The task tells whether all of them are in the page.
    @discardableResult
    func upload(_ count: Int, to target: MediaTarget, file: @escaping @MainActor (Int, URL) async throws -> UploadFile?) -> Task<Bool, Never> {
        connection.uploadStarted()
        return BackgroundWork.run("Upload") { [self] in
            defer { connection.uploadEnded() }
            guard let serverURL = dependencies.serverURL, let sendUpload = dependencies.sendUpload else { return false }
            var attachments: [Attachment] = []
            for index in 0..<count {
                do {
                    guard let prepared = try await file(index, serverURL) else { continue }
                    defer { prepared.remove() }
                    attachments.append(try await sendUpload(prepared))
                } catch {
                    dependencies.postAppNotice?(String(localized: "Not uploaded: \(error.userMessage)"))
                }
            }
            guard !attachments.isEmpty else { return false }
            guard await insertUploads(attachments, to: target) == .applied else {
                dependencies.postAppNotice?(String(localized: "The upload couldn't be added to “\(connection.noticeTitle)”."))
                return false
            }
            // Until the page's next save the new block is only in the editor's memory, which iOS may end from here on.
            if !dependencies.isInFront() { await saveUnsentChanges() }
            return attachments.count == count
        }
    }

    /// Pictures pasted into the active text go below the line, as ones picked from Photos; where it can't have one below it
    /// (a toggle's title), below its top-level block. All are loaded right away: by the time the first is uploaded, the
    /// clipboard may hold something else.
    func pastePictures(_ pictures: EditorPasteProxy.Pictures) {
        guard let active else { return }
        // Counted before the engine answers: leaving the page right after the paste closed the engine.
        connection.uploadStarted()
        Task {
            defer { connection.uploadEnded() }
            let loads = await pictures.value
            guard !loads.isEmpty else { return }
            // After the line, also while it is empty: nothing takes the place of a line being edited (`insertBlocks`).
            let fits = await engine?.fits(BlockPlace(target: active.ref.target, position: .after), candidates: [[PMNode(type: "image")]])
            let placement: BlockPlacement = fits?.first == true ? .replaceOrAfter(active.ref) : .afterTopLevel(active.ref)
            upload(loads.count, to: MediaTarget(placement: placement, asAttachment: false)) { index, server in
                let (data, type) = try await loads[index].value
                return try await UploadFile.image(data, type: type, server: server)
            }
        }
    }

    /// Inserts uploads in selection order: as attachment cards after "File attachment" (like the web client),
    /// otherwise embedded by type.
    @discardableResult
    func insertUploads(_ attachments: [Attachment], to target: MediaTarget) async -> EngineResult {
        if let replacing = target.replacing, let upload = attachments.first {
            return await replaceImage(replacing, with: upload)
        }
        return await insertBlocks(attachments.map { $0.contentNode(asAttachment: target.asAttachment) }, placement: target.placement, focus: nil)
    }

    /// The upload's file in the image, which keeps its place: its alignment, width and link. The old picture's alt text,
    /// height and aspect ratio go with it. Gone meanwhile (deleted, replaced by a collaborator), nothing changes. The
    /// web's "Replace image" (0.98.2) inserts the file as a new image above instead and leaves the old one.
    private func replaceImage(_ replacement: ImageReplacement, with upload: Attachment) async -> EngineResult {
        guard upload.isImage, let path = replacedPath(replacement), let image = node(at: path) else { return .refused }
        let file = upload.contentNode(asAttachment: false).attrs ?? [:]
        return await setAttributes(of: NodeRef(path: path, node: image), [
            "src": file["src"] ?? .null, "attachmentId": file["attachmentId"] ?? .null, "size": file["size"] ?? .null,
            "alt": .null, "height": .null, "aspectRatio": .null,
        ])
    }

    /// Where the image to replace is now: at its place while it is there unchanged, otherwise the one image like it (blocks
    /// before it came or went during the upload), otherwise the one image with its file (a collaborator changed its alt
    /// text); none where several are. shortcut: an unchanged copy of it (Duplicate) that blocks before them moved into its
    /// place takes the photo; Yjs positions through the engine would tell the copies apart, if that turns up.
    private func replacedPath(_ replacement: ImageReplacement) -> [Int]? {
        if node(at: replacement.path) == replacement.image { return replacement.path }
        let alike = document.paths { $0 == replacement.image }
        if alike.count == 1 { return alike[0] }
        guard alike.isEmpty, let file = replacement.image.string("src") else { return nil }
        let withFile = document.paths { $0.type == "image" && $0.string("src") == file }
        return withFile.count == 1 ? withFile[0] : nil
    }

    func cancelMedia() {
        mediaPlacement = nil
        pendingMedia = nil
    }

    // MARK: Synced blocks

    /// Embeds a synced block copied in the app at the placement.
    func pasteSyncedBlock(placement: BlockPlacement) async {
        guard let reference = SyncedBlockClipboard.read() else {
            notice = String(localized: "There is no synced block on the clipboard.")
            return
        }
        await insertSyncedReference(reference, placement: placement)
    }

    func insertSyncedReference(_ reference: SyncedBlockClipboard.Reference, placement: BlockPlacement) async {
        let node = PMNode(type: "transclusionReference", attrs: [
            "sourcePageId": .string(reference.sourcePageId), "transclusionId": .string(reference.transclusionId),
        ])
        await insertBlocks([node], placement: placement, focus: .after)
    }

    /// Reference pasted into the active text: embeds it as a synced block in its place (or after it).
    func pasteSyncedReferenceIntoActive(_ reference: SyncedBlockClipboard.Reference) {
        guard let active else { return }
        let location = insertLocation(of: active)
        let placement: BlockPlacement = location == .topLevel || location == .container ? .replaceOrAfter(active.ref) : .afterTopLevel(active.ref)
        Task { await insertSyncedReference(reference, placement: placement) }
    }

    /// Turns the active top-level block into a synced block (like "Turn into" in the web client).
    func wrapActiveInSyncedBlock() async {
        guard let active, active.ref.isTopLevel else { return }
        await convert(active.ref, to: "syncedBlock")
    }

    /// Unsyncs a synced block's source: its content, including unsaved input inside, stays as normal blocks (`unsync` in
    /// Engine/src/conversions.ts).
    func unsyncSource(_ ref: NodeRef) async {
        guard let engine else { return }
        await flush()
        if active != nil { deactivate() }
        report(await engine.unsync(ref.target))
    }

    /// Unsyncs an embedded synced block once the server returned its content. It has no id, so the engine finds it where
    /// it is by then (`replaceReference`): a collaborator (or an edit before it) may have moved it meanwhile. Gone from
    /// the page already (a second tap's late answer), nothing happens.
    func unsyncReference(_ reference: PMNode, at ref: NodeRef, content nodes: [PMNode]) async {
        // Input in a block without an id is saved by its place, which the embed's blocks move.
        await flush()
        guard let engine, let sourcePageId = reference.string("sourcePageId"), let transclusionId = reference.string("transclusionId"),
              node(at: ref.path) == reference || document.path(where: { $0 == reference }) != nil
        else { return }
        if active != nil { deactivate() }
        report(await engine.replaceReference(at: ref.path, sourcePageId: sourcePageId, transclusionId: transclusionId, with: nodes))
    }

    /// Puts a template's blocks into a blank page, as the web's "Get started with" does; `false` once it isn't blank.
    func fill(with nodes: [PMNode]) async -> Bool {
        guard let engine, isBlank, !nodes.isEmpty else { return false }
        if active != nil { deactivate() }
        guard let first = topLevel.first else {
            return report(await engine.insertBlocks(nodes, relativeTo: nil, position: .after))
        }
        guard let block = await currentBlock(first.ref) else { return false }
        return report(await engine.replaceBlock(block.ref.target, withNodes: nodes, expected: block.source))
    }

    /// Replaces a block with others (unsyncing: the content instead of the wrapper or the reference).
    func replace(_ ref: NodeRef, withNodes nodes: [PMNode]) async {
        await replace(ref) { _ in nodes }
    }

    /// A PDF to an attachment, or an attachment to a PDF or an audio block (`NodeFactory.fileBlock`), with its file;
    /// refused when the block isn't one of those any more.
    func convertFile(_ ref: NodeRef, to type: String) async {
        await replace(ref) { NodeFactory.fileBlock(type, from: $0).map { [$0] } }
    }

    /// Replaces a block with others made from it as the engine holds it now (`currentBlock`), so they keep what a
    /// collaborator typed in it since; refused when `build` makes nothing of it.
    private func replace(_ ref: NodeRef, building build: (PMNode) -> [PMNode]?) async {
        guard let engine, let block = await currentBlock(ref) else { return }
        guard let nodes = build(block.latest) else {
            report(.refused)
            return
        }
        if active != nil { deactivate() }
        report(await engine.replaceBlock(block.ref.target, withNodes: nodes, expected: block.source))
    }

    // MARK: Columns

    /// Changes the column count like the web client (`setColumnCount` in Engine/src/conversions.ts): new columns are
    /// empty, removed ones merge into the last kept one.
    func setColumnCount(_ count: Int, at path: [Int]) async {
        guard let engine, (2...5).contains(count), let shown = node(at: path), shown.type == "columns", count != shown.children.count
        else { return }
        // Its input goes first: the engine merges the columns it has.
        await flush()
        if let active, active.ref.path.starts(with: path), active.ref.path.count > path.count, active.ref.path[path.count] >= count - 1 {
            // The active block is in a column that gets merged: end editing.
            deactivate()
        }
        report(await engine.setColumnCount(NodeRef(path: path, node: shown).target, count: count))
    }

    // MARK: Tabs

    /// The label of a tab node as plain text.
    static func tabLabel(of tab: PMNode) -> String {
        tab.children.first { $0.type == "tabLabel" }?.plainText ?? ""
    }

    /// Adds a tab at the end like the web's "+" ("Tab N", unlocalized as there); returns its path.
    @discardableResult
    func addTab(to tabsRef: NodeRef) async -> [Int]? {
        guard let engine, let (path, tabs) = document.locate(tabsRef), let last = tabs.children.last else { return nil }
        if active != nil { deactivate() }
        let lastRef = NodeRef(path: path + [tabs.children.count - 1], node: last)
        let tab = NodeFactory.tab(label: "Tab \(tabs.children.count + 1)")
        // Where the engine put it: counted in this copy, a tab a collaborator just added would be shown instead.
        let (applied, placed) = await engine.placeBlocks([tab], at: lastRef.target, position: .after, expected: nil)
        return report(applied) ? placed : nil
    }

    /// Sets a tab's label; empty or unchanged labels are left alone, as on the web.
    func renameTab(_ tabRef: NodeRef, to label: String) async {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let engine, let (path, tab) = document.locate(tabRef), !label.isEmpty, label != Self.tabLabel(of: tab),
              let index = tab.children.firstIndex(where: { $0.type == "tabLabel" })
        else { return }
        let labelRef = NodeRef(path: path + [index], node: tab.children[index])
        report(await engine.replaceBlock(labelRef.target, with: PMNode(type: "tabLabel", content: [PMNode(type: "text", text: label)])))
    }

    /// A copy right after the tab, as the web's "Duplicate": same label and content, new ids.
    func duplicateTab(_ tabRef: NodeRef) async {
        await duplicate(tabRef)
    }

    /// Moves a tab before or after another tab of the same block.
    func moveTab(_ tabRef: NodeRef, to destination: NodeRef, before: Bool) async {
        guard let engine, tabRef != destination else { return }
        if active != nil { deactivate() }
        report(await engine.moveBlock(tabRef.target, to: destination.target, position: before ? .before : .after))
    }

    /// Deletes a tab; deleting the last one removes the tabs block, as on the web.
    func deleteTab(_ tabRef: NodeRef, in tabsRef: NodeRef) async {
        guard let (_, tabs) = document.locate(tabsRef) else { return }
        if let active, active.ref.path.starts(with: tabs.children.count == 1 ? tabsRef.path : tabRef.path) { deactivate() }
        await delete(tabs.children.count == 1 ? tabsRef : tabRef)
    }

    // MARK: Footnotes

    /// Tap on a footnote number: cursor to the end of its text in the page-end list (like a double-click on the web).
    @discardableResult
    func focusFootnote(dataId: String) -> Bool {
        guard isEditable, let listIndex = document.children.firstIndex(where: { $0.type == "footnotes" }) else { return false }
        let footnotes = document.children[listIndex]
        guard let index = footnotes.children.firstIndex(where: { $0.string("data-id") == dataId }),
              let paragraph = footnotes.children[index].children.last, PMNode.editableTextTypes.contains(paragraph.type)
        else { return false }
        let path = [listIndex, index, footnotes.children[index].children.count - 1]
        activate(NodeRef(path: path, node: paragraph), node: paragraph, cursor: .end)
        return true
    }

    // MARK: Inline atoms

    /// Tap on a status or math atom in the text (`AtomLink`): opens the sheet to edit it.
    func editAtom(blockIdentity: String, type: String, index: Int) {
        guard isEditable, let ref = ref(forIdentity: blockIdentity), let node = atom(ofType: type, in: ref, index: index) else { return }
        switch type {
        case "status":
            editorSheet = .status(.edit(ref: ref, index: index, atom: node), text: node.string("text") ?? "", color: node.string("color") ?? "gray")
        case "mathInline":
            editorSheet = .mathInline(.edit(ref: ref, index: index, atom: node), latex: node.string("text") ?? "")
        case "date":
            editorSheet = .date(.edit(ref: ref, index: index, atom: node), day: CalendarDay(node.string("date")) ?? CalendarDay(containing: .now))
        case "integrationMention":
            var target = MentionTarget(ref: ref, index: index, url: node.string("url") ?? "", provider: node.string("provider") ?? "")
            Task {
                target.canShowAsCard = await canShowAsCard(target)
                mentionActions = target
            }
        default:
            break
        }
    }

    /// Block for an identity (`NodeRef.identity`), e.g. from a link to an atom.
    func ref(forIdentity identity: String) -> NodeRef? {
        if identity.hasPrefix("path:") {
            let path = identity.dropFirst(5).split(separator: ".").compactMap { Int($0) }
            return node(at: path).map { NodeRef(path: path, node: $0) }
        }
        return document.locate(NodeRef(path: [], id: identity)).map { NodeRef(path: $0.path, node: $0.node) }
    }

    // MARK: Active text

    func activeCodeChanged() {
        guard let active, active.type == "codeBlock" else { return }
        // Also for the app's own changes (a collaborator's lines adopted): the next Return compares with what shows.
        let before = typedText
        typedText = activeCode
        guard session.codeChangeIsInput() else { return }
        // Three Returns at the code's end leave it, as on the web (TipTap's `exitOnTripleEnter`): the two empty lines and
        // the third Return go, and editing goes on in a paragraph after the block. From the change, not the key: the
        // on-screen keyboard's Return is no key press. Quick Returns can come as one change; pasted text isn't Returns.
        let added = activeCode.hasPrefix(before) ? activeCode.dropFirst(before.count) : ""
        if !added.isEmpty, added.allSatisfy({ $0 == "\n" }), activeCode.hasSuffix("\n\n\n"), insertionIndex() == activeText.endIndex,
           !leavesCode {
            activeCode = String(activeCode.dropLast(3))
            activeSelection = AttributedTextSelection(insertionPoint: activeText.endIndex)
            typedText = activeCode
            session.scheduleCommit()
            leavesCode = true
            Task {
                await insertTemplate(.paragraph, placement: .replaceOrAfter(active.ref))
                leavesCode = false
            }
            return
        }
        session.scheduleCommit()
    }

    /// Inserts a soft line break at the cursor, in place of selected text, as Return replaces it.
    func insertLineBreak() {
        guard active != nil else { return }
        let range: Range<AttributedString.Index>
        if case .ranges(let ranges) = activeSelection.indices(in: activeText), let first = ranges.ranges.first, let last = ranges.ranges.last {
            range = first.lowerBound..<last.upperBound
        } else {
            let index = insertionIndex()
            range = index..<index
        }
        let offset = activeText.characters.distance(from: activeText.startIndex, to: range.lowerBound)
        activeText.replaceSubrange(range, with: AttributedString(String(InlineAttributedText.lineBreak)))
        activeSelection = AttributedTextSelection(insertionPoint: activeText.characters.index(activeText.startIndex, offsetBy: offset + 1))
        session.scheduleCommit()
    }

    /// Cursor at the end of the active text block (the usual case while writing); false for code blocks.
    var isCursorAtEnd: Bool {
        guard let active, active.type != "codeBlock" else { return false }
        return insertionIndex() == activeText.endIndex
    }

    private func insertionIndex() -> AttributedString.Index {
        switch activeSelection.indices(in: activeText) {
        case .insertionPoint(let index): return index
        case .ranges(let ranges): return ranges.ranges.last?.upperBound ?? activeText.endIndex
        }
    }

    // MARK: - Commit

    /// Saves the active block's pending input and waits for it (`ActiveTextSession.flush`).
    func flush() async {
        await session.flush()
    }

    // MARK: - Return and Backspace
    //
    // The engine decides where the lines go, from its document as it is when the key arrives, and applies the edit in one
    // transaction (`enter`, `backspace`, Engine/src/keys.ts); the model shows it and puts the cursor where the engine
    // says. The model built these edits from its copy of the page, reading the engine's document for the blocks to send.

    private func handleReturn(_ active: Active) async {
        guard let engine else { return }
        let full = activeText
        guard let newline = full.characters.firstIndex(where: Self.isLineEnd) else { return }
        let afterStart = full.characters.index(after: newline)
        // Text pasted or dictated with line breaks: a typed Return makes one.
        if full.characters[afterStart...].contains(where: Self.isLineEnd) {
            await handleLines(active, text: full, caret: cursorOffset(), tailStaysInTitle: false)
            return
        }
        let before = AttributedString(full[full.startIndex..<newline])
        let after = AttributedString(full[afterStart..<full.endIndex])
        // Where the cursor goes in the new line: its start after a typed Return, where the text ends after two pasted
        // lines (the cursor after the paste, past the line break).
        let caretInAfter = cursorOffset() - full.characters.distance(from: full.startIndex, to: afterStart)
        // A toggle's title stays whole (web parity); any other line keeps the text before the cursor, and the text after
        // it goes to the new line.
        let keepsAll = active.type == "detailsSummary"
        let afterInlines = Self.inlines(from: after, base: activeFont)
        let moved = await splitLine(active, keeping: before, showing: keepsAll ? before + after : before,
                                    restoring: keepsAll ? [] : [after], at: before.characters.count) { line, base in
            await engine.enter(active.ref.target, keeping: line, after: afterInlines, base: base)
        }
        guard let cursor = moved else { return }
        let pastedInto = !keepsAll && caretInAfter > 0 && caretInAfter <= after.characters.count
        await focusAfterOperation(cursor.path, pastedInto ? .offset(caretInAfter) : .start)
    }

    /// Line breaks pasted or dictated into the line, `text` its text with them: each line goes where Return puts it, in one
    /// step of the engine (`enterLines`), and the cursor to where the pasted text ends (`caret`, its offset in `text`;
    /// the line's end without it). Key by key, 100 lines took seconds, the editor jumping from line to line, and in a
    /// toggle's title they ran together. `tailStaysInTitle`: what was after the cursor stays in a toggle's title, as on
    /// Return there; only with a `caret` known for sure, as a moved one would cut the title elsewhere.
    private func handleLines(_ active: Active, text: AttributedString, caret: Int?, tailStaysInTitle: Bool) async {
        guard let engine else { return }
        let typed = Self.lines(of: text)
        var lines = typed
        let lastStart = text.characters.count - lines[lines.count - 1].characters.count
        var caretInLast = caret.flatMap { $0 >= lastStart ? $0 - lastStart : nil }
        if active.type == "detailsSummary", tailStaysInTitle, let split = caretInLast {
            let last = lines[lines.count - 1]
            let cut = last.characters.index(last.startIndex, offsetBy: split)
            lines[0] += AttributedString(last[cut...])
            lines[lines.count - 1] = AttributedString(last[..<cut])
            caretInLast = nil
        }
        let rest = lines.dropFirst().map { Self.inlines(from: $0, base: activeFont) }
        // Refused, the other lines go back after the first line's text, before what stayed in a toggle's title.
        let moved = await splitLine(active, keeping: lines[0], showing: lines[0], restoring: Array(lines.dropFirst()),
                                    at: typed[0].characters.count) { line, base in
            await engine.enterLines(active.ref.target, keeping: line, lines: rest, base: base)
        }
        guard let cursor = moved else { return }
        await focusAfterOperation(cursor.path, caretInLast.map { .offset($0) } ?? .end)
    }

    /// What Return and pasted or dictated lines share: the line, `text` its text, goes to the engine with its base
    /// (`send`) while the editor shows `shown`, and the cursor the engine gives comes back for the caller to focus.
    /// Refused or with no engine (nil), the line stays as typed, without the line breaks: `lines`, the text for the lines
    /// after it, goes back where it was taken out of `shown`, after its first `cut` characters, into the editor's text as
    /// it is by then. Set back to the text from before the key, the line lost what was typed meanwhile, and its save.
    private func splitLine(_ active: Active, keeping text: AttributedString, showing shown: AttributedString,
                           restoring lines: [AttributedString], at cut: Int,
                           send: (_ line: PMNode, _ base: PMNode?) async -> KeyResult) async -> EngineCursor? {
        session.adopt(shown)
        // Not typed: taken in as such (`takeInTypedText`), the report of it that follows counted as input.
        typedText = String(activeText.characters)
        session.cancelCommit()

        let font = activeFont, rest = lines.reduce(AttributedString(), +)
        let node = { (text: AttributedString) in
            let inlines = Self.inlines(from: text, base: font)
            return PMNode(type: active.type, attrs: active.attrs, content: inlines.isEmpty ? nil : inlines)
        }
        let withRest = { (text: AttributedString) in
            var text = text
            text.insert(rest, at: Self.cutIndex(cut, of: shown, in: text))
            return text
        }
        let line = node(text)
        let kept = session.currentNode() ?? line
        session.overrides[active.ref.identity] = kept
        let base = session.takeBase(of: active.ref, sending: kept), save = session.nextSave()
        let result = await send(line, base)
        guard case .moved(let cursor) = result else {
            if result == .refused { report(.refused) }
            // By its id: a collaborator's line above may have moved it.
            let isEdited = self.active?.ref.identity == active.ref.identity
            if isEdited {
                if session.base == kept { session.base = base }
                if !rest.characters.isEmpty { activeText.insert(rest, at: Self.cutIndex(cut, of: shown, in: activeText)) }
                // Saved with the next input or when editing ends: an applied save now would hide the message at once.
                session.overrides[active.ref.identity] = session.currentNode()
            } else if result == .unavailable, document.locate(active.ref) != nil {
                // Editing ended as the engine did: the line is whole again there too.
                let line = session.overrides[active.ref.identity] ?? kept
                session.overrides[active.ref.identity] = node(withRest(Self.editorText(from: line.children)))
                sessionShowsInput()
            }
            if result == .unavailable, session.overrides[active.ref.identity] != nil {
                // Kept for the engine's return, as any input (`ActiveTextSession`), on what the line was before the key.
                // Where the save before the key sent the same text, the line can't tell which of the two was done.
                let last = node(lines.last ?? AttributedString()).plainText
                session.keep(active.ref, base: base, save: save, split: base == kept ? nil : (kept, last, node(withRest(shown))))
                if isEdited { session.scheduleCommit(debounce: .zero) }
            }
            return nil
        }
        // Input typed meanwhile stored a newer override; it stays pending so its commit writes it.
        if session.overrides[active.ref.identity] == kept { session.overrides[active.ref.identity] = nil }
        session.saveRefused = false
        report(.applied)
        return cursor
    }

    /// The place in `text`, `shown` with input typed since, that was in `shown` after its first `cut` characters. While
    /// `text` still begins with those and the character after them, the input went after the place: there. Else before
    /// what followed it while `text` still ends with that (nothing after a Return: the end, after what was typed there),
    /// else after what came before it while `text` still begins with that, else the end. Looked for from the end first,
    /// input at a toggle title's end that ended as the title did took the lines in: "TiAtelHo" + "B" + "tel".
    private static func cutIndex(_ cut: Int, of shown: AttributedString, in text: AttributedString) -> AttributedString.Index {
        let characters = text.characters
        let tail = shown.characters.dropFirst(cut)
        let same = zip(characters, shown.characters).prefix { $0 == $1 }.count
        if same > cut { return characters.index(characters.startIndex, offsetBy: cut) }
        if characters.suffix(tail.count).elementsEqual(tail) {
            return characters.index(characters.endIndex, offsetBy: -tail.count)
        }
        if same == cut { return characters.index(characters.startIndex, offsetBy: cut) }
        return characters.endIndex
    }

    /// Plain text with line breaks pasted into a toggle's title, at the cursor: what was after the cursor stays in the
    /// title, as on Return there, and the lines go into its content (`handleLines`). Pasted by the text view, a single
    /// break looked like a typed Return, and the lines ran into the title. True if it took the paste.
    private func pasteLinesIntoTitle(_ text: String) -> Bool {
        guard let active, active.type == "detailsSummary", text.contains(where: Self.isLineEnd),
              case .insertionPoint(let cursor) = activeSelection.indices(in: activeText) else { return false }
        let tail = AttributedString(activeText[cursor...])
        let combined = AttributedString(activeText[..<cursor]) + AttributedString(text) + tail
        // Counted in `combined`: a pasted accent or skin tone joins the character before the cursor there.
        let caret = combined.characters.count - tail.characters.count
        Task.immediate {
            typingSwitches += 1
            returnIsUnderway = true
            defer { typingSwitchEnded() }
            await handleLines(active, text: combined, caret: caret, tailStaysInTitle: true)
        }
        return true
    }

    /// The lines of `text`, split at its line breaks, with their formatting. Not at a line break within a line (U+2028,
    /// a hard break).
    private static func lines(of text: AttributedString) -> [AttributedString] {
        var lines: [AttributedString] = []
        var start = text.startIndex
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.characters.index(after: index)
            if isLineEnd(text.characters[index]) {
                lines.append(AttributedString(text[start..<index]))
                start = next
            }
            index = next
        }
        lines.append(AttributedString(text[start..<text.endIndex]))
        return lines
    }

    /// A line break that ends its line, as Return does: "\n", and the CR LF, CR or U+2029 that text from elsewhere ends
    /// its lines with, each a Character that isn't "\n" (CR LF is one Character). Not the hard break (U+2028), nor Word's
    /// break within a paragraph (U+000B) and the other newlines that end no paragraph.
    static func isLineEnd(_ character: Character) -> Bool {
        ["\n", "\r", "\r\n", "\u{2029}"].contains(character)
    }

    /// Backspace at a block's start: joins it with the text block before, removes it (an empty line after a table …),
    /// leaves the list (a first item), turns from an empty code block into a paragraph, removes an image, a divider or
    /// another block without content right before it (from an empty line, the first Backspace marks that block) or does
    /// nothing, as the engine decides (`backspace`). A join or a removal shows at once where the engine said it goes
    /// (`answers`), so text typed right after the key lands there.
    private func joinBackward(_ active: Active) async {
        guard let engine else { return }
        // A code block comes here only empty (`backspaceAtStart`).
        let typed = active.type == "codeBlock" ? [] : Self.inlines(from: activeText, base: activeFont)
        let plan = activeAnswers?.backspace.map { typed.isEmpty ? $0.empty : $0.text }
        // From an empty line, the block without content before it is marked first, where the web takes the line away and
        // selects the block: the line stays here, and the keyboard with it. The next Backspace removes the block.
        if case .select(let path)? = plan, markedBlockPath != path {
            // Only the block right before the line: answers from before a change above it can name another one there.
            if path == Self.sibling(of: active.ref.path, offset: -1) { mark(path) }
            return
        }
        let marked = markedBlockPath
        unmark()
        if plan == .nothing { return }
        // Its input goes with it: into the text before, or away with the line. With the base it began from, so the engine
        // decides with the line as it holds it: a collaborator's words in it since go along instead of away. Read before
        // the join shows, which makes the block before the active one.
        let base = session.base
        let held = PMNode(type: active.type, attrs: active.attrs, content: typed.isEmpty ? nil : typed)
        // Also letters SwiftUI hasn't reported yet.
        let hasInput = session.overrides[active.ref.identity] != nil || base.map { looksTheSame($0, held) } == false
        session.cancelCommit()
        session.overrides[active.ref.identity] = nil
        let shown = plan.map { show($0, leaving: active, typed: typed) } ?? false
        let result = await engine.backspace(active.ref.target, holding: held, base: base, marked: marked)
        switch result {
        case .done(let done, let cursor):
            // A line that leaves its list with text stays the block being edited (its id goes along): what went with
            // the key is its base now, as after a save. With the base from before that input, the next save took the
            // input for a collaborator's and could write it twice.
            // So does a line whose block before went: the page follows it up by its id.
            if (done == .leave && !typed.isEmpty) || done.isRemovalBefore, self.active?.ref.id == active.ref.id, active.ref.id != nil { session.base = held }
            if shown {
                // Otherwise than shown (the page changed meanwhile): its document shows what happened.
                if case .join? = plan, done != plan { endEditingShownJoin() }
                return
            }
            switch done {
            case .join, .remove:
                if let cursor { await focusAfterOperation(cursor) } else { show(done, leaving: active, typed: typed) }
            case .leave, .plain, .removeBefore:
                if let cursor { await focusAfterOperation(cursor) }
            case .select, .nothing:
                session.scheduleCommit()
            }
        case .refused, .unavailable:
            if result == .refused { report(.refused) }
            if case .join? = plan, shown {
                endEditingShownJoin()
            } else if !shown, self.active?.ref.identity == active.ref.identity {
                // Its input stays: saved with the next input or when editing ends (an applied save now would hide the
                // message at once), or once the engine is back.
                if result == .refused { session.overrides[active.ref.identity] = session.currentNode() } else { session.scheduleCommit(debounce: .zero) }
            }
            // No longer edited, the line is still there without the engine, and its input goes in once that is back: it was
            // gone. Keys that waited are in the line with it already.
            if result == .unavailable, hasInput, self.active?.ref.identity != active.ref.identity, session.overrides[active.ref.identity] == nil {
                session.overrides[active.ref.identity] = held
                session.keep(active.ref, base: base)
                sessionShowsInput()
            }
        }
    }

    /// Shows Backspace's join or removal before the engine has done it: the text block before with both texts, the cursor
    /// where they meet; after a removal, the end of the text before (a table's last cell, a closed toggle's title), or no
    /// editing without one. False for what it doesn't show.
    @discardableResult
    private func show(_ plan: BackspacePlan, leaving active: Active, typed: [PMNode]) -> Bool {
        switch plan {
        case .join(let path):
            // Only where the page shows that block right before the line: answers from a document the page doesn't show
            // yet (a collaborator's change above) can name another block there.
            guard document.lastTextBlock(before: active.ref.path)?.path == path, let previous = node(at: path),
                  PMNode.editableTextTypes.contains(previous.type) else { return false }
            let children = previous.children + typed
            // In the editor's characters, the unit `.offset` counts in: a mention or a line break isn't its plain text.
            activate(NodeRef(path: path, node: previous), node: PMNode(type: previous.type, attrs: previous.attrs, content: children.isEmpty ? nil : children),
                     cursor: .offset(Self.editorText(from: previous.children).characters.count), byKey: true)
            return true
        case .remove:
            if let target = document.lastTextBlock(before: active.ref.path), let node = node(at: target.path) {
                activate(target, node: node, cursor: .end, byKey: true)
            } else {
                endEditing()
            }
            return true
        case .leave, .plain, .removeBefore, .select, .nothing:
            return false
        }
    }

    /// Ends editing a join shown before the engine refused it or did otherwise, without saving the shown text: it would
    /// put the line's text into the block before a second time.
    private func endEditingShownJoin() {
        if let active { session.overrides[active.ref.identity] = nil }
        session.cancelCommit()
        endEditing()
    }


    // MARK: - Block operations

    /// Turns the line at `ref` into `template` where it is (`convert`).
    func convert(_ ref: NodeRef, to template: BlockTemplate) async {
        await convert(ref, to: template.rawValue)
    }

    /// Turns the line at `ref` into `kind` where it is, from the engine's block then (`convert` in
    /// Engine/src/conversions.ts); the cursor goes to the end of the new block's first line. The model built the new block
    /// from the engine's document read beforehand, and the engine refused it when a collaborator changed the block in
    /// between.
    private func convert(_ ref: NodeRef, to kind: String) async {
        await editLine(ref, focus: .end) { engine in await engine.convert(ref.target, to: kind) }
    }

    /// ⌘⌥D, as the web's `toggleDetails`: in a toggle the innermost one around the line dissolves into its title and its
    /// content, the cursor staying in the line; elsewhere the line goes into a new open toggle, the cursor into its empty
    /// title (`toggleDetailsEdit` in Engine/src/conversions.ts). The app's "toggle" conversion makes the line the title.
    func toggleActiveDetails() async {
        guard let active else { return }
        // Where the web's key does nothing, nothing happens: no toggle around the line, and none fits in its place (an
        // item's first line). Sent anyway, the engine's refusal ended editing with a notice.
        guard activeAncestorPath(ofType: "details") != nil || conversionTemplates.contains(.toggle) else { return }
        await editLine(active.ref) { engine in await engine.toggleDetails(active.ref.target) }
    }

    /// An edit of the line at `ref` the engine makes from its block then (a conversion, ⌘⌥D's toggle); the cursor goes to
    /// the line the engine names, at `focus` (a conversion: the end of the new block's first line) or else where it says.
    private func editLine(_ ref: NodeRef, focus: CursorRequest? = nil, _ edit: (any DocumentEngine) async -> KeyResult) async {
        guard let engine else { return }
        // Its input goes first: the engine turns the block it has.
        await flush()
        if active?.ref.identity == ref.identity { session.dropActive() }
        switch await edit(engine) {
        case .moved(let cursor):
            report(.applied)
            if let focus { await focusAfterOperation(cursor.path, focus) } else { await focusAfterOperation(cursor) }
        case .refused: report(.refused)
        case .unavailable: break
        }
    }

    /// The active block is in a list item: the toolbar offers to indent and outdent the item.
    var isInListItem: Bool { active?.itemPath != nil }

    /// Whether the active block's list item can go a level in and out, as the engine says; nil before it answered, when
    /// the toolbar offers neither: a tap then ended in a refusal where the step doesn't apply.
    var activeItemLevels: ItemLevels? { activeAnswers?.itemLevels }

    /// Moves the active block's list item one level in or out, as Tab and Shift-Tab do on the web (`moveItemLevel`,
    /// Engine/src/steps.ts). The block keeps its id and stays the one being edited: the page follows it to its new place
    /// (`followMovedBlocks`), with the keyboard and the cursor as they are.
    func moveActiveItemLevel(inward: Bool) async {
        guard let engine, let active, active.itemPath != nil else { return }
        // Its input goes first: the engine moves the item it has.
        await flush()
        // A block without an id (code in an item) is found only by its place, which changes: its editing ends.
        if active.ref.id == nil { deactivate() }
        guard report(await engine.moveItemLevel(active.ref.target, inward: inward)) else { return }
        // Its new place shows now, not with the next document event: the buttons are for the item where it is.
        if let latest = await engine.currentDocument() { adopt(latest) }
    }

    func toggleTask(itemPath: [Int]) async {
        guard let engine, let item = node(at: itemPath), item.type == "taskItem" else { return }
        report(await engine.setAttributes(.path(itemPath, type: item.type), attributes: ["checked": .bool(!(item.bool("checked") ?? false))]))
    }

    /// What the bar's trash takes now (`PMNode.trashPath`): the active block or one around it; nil where nothing would go.
    var trashTarget: NodeRef? {
        guard let active, let path = document.trashPath(for: active.ref.path, isEmpty: activeText.characters.isEmpty) else { return nil }
        return node(at: path).map { NodeRef(path: path, node: $0) }
    }

    /// The bar's trash, once its question is answered, which named a block of `type`: a collaborator may have changed the
    /// page since, and another kind of block stays. One around the line is found from the line, by its id (`deleteBlock`).
    func trash(_ type: String?) async {
        guard let engine, let asked = active?.ref.identity else { return }
        // What was typed goes in first: Undo then brings it back.
        await flush()
        // Editing may have moved on to another line meanwhile.
        guard let line = active?.ref, line.identity == asked, let target = trashTarget, target.type == type else { return }
        let result = await engine.deleteBlock(line.target, around: target == line ? nil : type)
        // Only now: without an engine to take the deletion, the line stays, and so does its input.
        if result.isApplied, active?.ref.identity == asked { session.dropActive() }
        report(result)
    }

    func delete(_ ref: NodeRef) async {
        guard let engine else { return }
        // Otherwise a pending commit would write into the deleted block and show an error.
        if active?.ref == ref { session.dropActive() }
        session.overrides[ref.identity] = nil
        report(await engine.deleteBlock(ref.target))
    }

    func duplicate(_ ref: NodeRef) async {
        // A list item's first line stands for its item: copied alone, it became a second line of the same item.
        var ref = ref
        if ref.path.last == 0, let around = enclosingItemPath(ref.path), around == Array(ref.path.dropLast()), let item = latestNode(at: around) {
            ref = NodeRef(path: around, node: item)
        }
        // Uses the latest text, even if the last input hasn't reached the engine yet.
        guard let engine, let node = latestNode(at: ref.path) else { return }
        if active != nil { deactivate() }
        report(await engine.insertBlocks([node.strippingIds().markingHTMLCopies(on: document)], relativeTo: ref.target, position: .after))
    }

    /// Moves an element of the arrange sheet (`elements`) to another row. A list's item moves on its own, and a block
    /// moved between a list's items splits it, as the engine's `move` has it (Engine/src/steps.ts).
    func moveBlocks(from source: IndexSet, to destination: Int) async {
        guard let engine, let sourceIndex = source.first else { return }
        let blocks = elements
        guard blocks.indices.contains(sourceIndex) else { return }
        let targetIndex = destination > sourceIndex ? destination - 1 : destination
        guard targetIndex != sourceIndex, blocks.indices.contains(targetIndex) else { return }
        report(await engine.moveBlock(blocks[sourceIndex].ref.target, to: blocks[targetIndex].ref.target, position: targetIndex > sourceIndex ? .after : .before))
    }

    /// Moves an element (drag/drop, `elements`) before or after another.
    func moveBlock(identity: String, relativeTo destination: NodeRef, before: Bool) async {
        guard let engine, let source = elements.first(where: { $0.ref.identity == identity }), source.ref != destination else { return }
        if active != nil { deactivate() }
        report(await engine.moveBlock(source.ref.target, to: destination.target, position: before ? .before : .after))
    }

    // MARK: - Tables

    /// Table, row and column of the active block (if it is in a cell).
    var activeTablePosition: TablePosition? {
        active.flatMap { TablePosition(of: $0.ref.path, in: document) }
    }

    /// What the cell allows (merging, splitting, moving, sorting) is the engine's to say (`answers`); the app kept its own
    /// copy of the grid's rules.
    var activeTableState: TableState? {
        guard let position = activeTablePosition, let table = node(at: position.tablePath),
              let cell = node(at: [position.row, position.column], in: table)
        else { return nil }
        return TableState(table: table, cell: cell, applies: activeAnswers?.tableCommands ?? [],
                          align: activeAlignment)
    }

    func editTable(_ edit: TableEdit) async {
        guard let engine, activeTablePosition != nil, !editsTable else { return }
        editsTable = true
        defer { editsTable = false }
        // The cell's typed text goes first: the edit can move its block or remove it.
        await flush()
        guard let cellBlock = active?.ref, let position = activeTablePosition else { return }
        // Through the cell's block, by its id: the table's path in this copy, which lags behind a collaborator's blocks
        // above, could reach the table beside it, and a deletion took that.
        let (result, focus) = await engine.tableCommand(cellBlock.target, cell: [position.row, position.column], command: edit.engineCommand)
        guard report(result), let focus, let latest = await engine.currentDocument() else { return }
        show(latest)
        // The table is gone: deleted, or its only row or column.
        guard !focus.isEmpty else {
            deactivate()
            return
        }
        if !edit.movesCursor, let active, active.ref.id != nil, document.locate(active.ref) != nil {
            // The block stays edited with its cursor, in its new place and with what changed (its alignment). Input
            // typed meanwhile stays: its save keeps the engine's changes (`rebase`).
            if session.overrides[active.ref.identity] == nil { adoptActiveBlock() } else { followMovedBlocks() }
            return
        }
        // To the cell's first text (into a list's first item); a cell starting with an image or formula ends editing.
        let path = document.textPath(from: focus)
        pendingFocus = (path, { _ in .end })
        adopt(latest)
        pendingFocus = nil
        if active?.ref.path != path { deactivate() }
    }

    func undo() async { await queueHistoryStep(redo: false) }
    func redo() async { await queueHistoryStep(redo: true) }

    /// Runs the step after the one under way (`historyStep`).
    private func queueHistoryStep(redo: Bool) async {
        let previous = historyStep
        let step = Task { [weak self] in
            await previous?.value
            await self?.stepHistory(redo: redo)
        }
        historyStep = step
        await step.value
    }

    /// Undo/redo through the engine's Yjs history (like the web editor), after flushing pending input into it. The
    /// active editor then adopts its block's new state, or it would keep its old text and write it back on typing.
    private func stepHistory(redo: Bool) async {
        guard let engine else { return }
        await flush()
        switch redo ? await engine.redo() : await engine.undo() {
        case .applied: break
        // TipTap refuses an empty history; the button used to do nothing without a word.
        case .refused:
            notice = redo ? String(localized: "Nothing to redo.") : String(localized: "Nothing to undo.")
            return
        case .unavailable: return
        }
        guard let latest = await engine.currentDocument() else { return }
        show(latest)
        // Input typed meanwhile stays: its save goes onto the undone block (`rebase`). Adopted, it became its own base, and
        // the engine saw nothing typed.
        if inputGoesOntoTheStep() { followMovedBlocks() } else { adoptActiveBlock() }
    }

    /// Whether there is input the engine puts onto the active block as an undo or redo left it: same type, and another
    /// stretch of the line changed (`rebase` in Engine/src/rebase.ts). Elsewhere the save would replace the block whole and
    /// take the step back. A block without an id could be its neighbour by now.
    private func inputGoesOntoTheStep() -> Bool {
        guard let active, active.ref.id != nil, session.overrides[active.ref.identity] != nil,
              let base = session.base, let local = session.currentNode(),
              let current = engineDocument?.locate(active.ref)?.node, current.type == base.type, local.type == base.type
        else { return false }
        let mine = changedStretch(of: base, to: local), theirs = changedStretch(of: base, to: current)
        return mine.upperBound <= theirs.lowerBound || theirs.upperBound <= mine.lowerBound
    }

    /// The stretch of `old`'s content that differs in `new`, character by character with its marks, as the editor shows them
    /// (`looksTheSame`); empty at the end without a difference.
    private func changedStretch(of old: PMNode, to new: PMNode) -> Range<Int> {
        let units = { (node: PMNode) in
            self.shownInlines(node.children).flatMap { child in child.text?.map { PMNode(type: child.type, marks: child.marks, text: String($0)) } ?? [child] }
        }
        let old = units(old), new = units(new), shorter = min(old.count, new.count)
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let suffix = zip(old.reversed(), new.reversed()).prefix(shorter - prefix).prefix { $0 == $1 }.count
        return prefix..<(old.count - suffix)
    }

    /// Adopts the active block's type, attrs and content from the document; ends editing if it is gone. After undo or redo
    /// the cursor keeps its offset, after a collaborator's change it moves with the text around it.
    private func adoptActiveBlock(followingChange: Bool = false) {
        guard let current = active else { return }
        guard let (path, node) = document.locate(current.ref) else {
            deactivate()
            return
        }
        var (start, end) = selectedOffsets()
        active = Active(ref: NodeRef(path: path, node: node), type: node.type, attrs: node.attrs, itemPath: enclosingItemPath(path))
        let text = node.type == "codeBlock" ? AttributedString(node.plainText) : Self.editorText(from: node.children)
        if followingChange {
            // Both ends of a selection move with the text around them: with its end alone, as a cursor, a word selected
            // while a collaborator typed in the line was no longer selected. A start where their text goes in moves past it.
            let old = Array(activeText.characters), new = Array(text.characters)
            start = Self.offset(start, movedFrom: old, to: new, after: start < end)
            end = Self.offset(end, movedFrom: old, to: new)
        }
        session.show(node, as: text)
        if followingChange {
            // Right away, in the same update as the text: a cursor request would hide the caret meanwhile, on every change
            // while a collaborator types.
            let count = activeText.characters.count
            let index = { self.activeText.characters.index(self.activeText.startIndex, offsetBy: min($0, count)) }
            activeSelection = start < end ? AttributedTextSelection(range: index(start)..<index(end)) : AttributedTextSelection(insertionPoint: index(end))
        } else if node.type != "codeBlock" {
            cursorRequest = .offset(end)
        }
    }

    /// The selection's start and end as character offsets into the active text; both the cursor's without a selection.
    private func selectedOffsets() -> (start: Int, end: Int) {
        let offset = { self.activeText.characters.distance(from: self.activeText.startIndex, to: $0) }
        let end = offset(insertionIndex())
        guard case .ranges(let ranges) = activeSelection.indices(in: activeText), let first = ranges.ranges.first else { return (end, end) }
        return (offset(first.lowerBound), end)
    }

    /// Where an offset in `old` lies in `new`, `new` being `old` with one stretch changed (a collaborator's edit): before
    /// the change it stays, after it it moves by the change in length, inside it goes to the change's end. Right at the
    /// change's start it stays before it, or goes past it `after`.
    static func offset<Unit: Equatable>(_ offset: Int, movedFrom old: [Unit], to new: [Unit], after: Bool = false) -> Int {
        let shorter = min(old.count, new.count)
        var prefix = 0
        while prefix < shorter, old[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shorter - prefix, old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        if offset < prefix || offset == prefix && !after { return offset }
        if offset >= old.count - suffix { return offset + new.count - old.count }
        return new.count - suffix
    }

    /// A block's current state, including unsaved input.
    private func latestNode(at path: [Int]) -> PMNode? {
        if let active, active.ref.path == path, let node = session.currentNode() { return node }
        return node(at: path, in: withOverrides(document))
    }

    /// The block a structural edit replaces (an atom, a card, a template), as the engine has it now: pending input is
    /// written first, as typing writes it, and the block is read from the engine's document, not from this copy, which
    /// lags behind while someone types. Built from this copy, a replacement used to overwrite what a collaborator typed
    /// since, without notice. `source` goes with the replacement as its expected state, so the engine refuses it if the
    /// block changes before it arrives; `latest` has input still pending over it. Nil, and said, when the block is gone
    /// or there is no engine.
    private func currentBlock(_ ref: NodeRef) async -> (ref: NodeRef, source: PMNode, latest: PMNode)? {
        guard let engine else { return nil }
        await flush()
        guard let current = await engine.currentDocument() else {
            report(.unavailable)
            return nil
        }
        let found = ref.id == nil ? ref.path : current.locate(ref)?.path
        guard let found, let source = node(at: found, in: current), ref.type == nil || source.type == ref.type else {
            report(.refused)
            return nil
        }
        return (NodeRef(path: found, node: source), source, node(at: found, in: withOverrides(current)) ?? source)
    }

    // MARK: - Helpers

    /// The node at `path` in `root`, the page's document by default (DocumentTree.swift).
    func node(at path: [Int], in root: PMNode? = nil) -> PMNode? {
        (root ?? document).node(at: path)
    }

    private func enclosingItemPath(_ path: [Int]) -> [Int]? {
        document.ancestorPath(of: path, types: ["listItem", "taskItem"])
    }

    /// A document with the local, unconfirmed changes applied.
    private func withOverrides(_ root: PMNode) -> PMNode {
        session.withOverrides(root)
    }

    /// Inline nodes from the editor text (with the formatting that arrives only as SwiftUI attributes while typing).
    static func inlines(from text: AttributedString, base: Font) -> [PMNode] {
        InlineAttributedText.inlines(from: EditorText.normalized(text, base: base))
    }

    /// Editor text from inline nodes (with the SwiftUI attributes that make the formatting visible while editing).
    static func editorText(from inlines: [PMNode]) -> AttributedString {
        EditorText.display(InlineAttributedText.attributedString(from: inlines))
    }

    /// The engine's `offset` into a text block's content (a character of text per UTF-16 unit, an inline node 1) in the
    /// editor's characters, which `CursorRequest.offset` counts in: a mention or a line break isn't its plain text.
    static func editorOffset(in node: PMNode, at offset: Int) -> Int {
        var before: [PMNode] = [], left = offset
        for child in node.children where left > 0 {
            guard let text = child.text else {
                before.append(child)
                left -= 1
                continue
            }
            let units = text.utf16.count
            before.append(units <= left ? child : PMNode(type: child.type, attrs: child.attrs, marks: child.marks,
                                                         text: String(decoding: Array(text.utf16.prefix(left)), as: UTF16.self)))
            left -= min(units, left)
        }
        return editorText(from: before).characters.count
    }

    #if DEBUG
    /// Test hooks (`DOCMOST_DEBUG_FOCUS`, `DOCMOST_DEBUG_TYPE`, `DOCMOST_DEBUG_EDIT`), run after the first sync.
    func applyDebugHooks() async {
        if let text = DebugLaunch.editText, let engine {
            _ = await engine.insertBlocks([PMNode(type: "paragraph", content: [PMNode(type: "text", text: text)])], relativeTo: nil, position: .after)
        }
        if let target = DebugLaunch.focusTarget {
            var path = [target.block]
            if let item = target.item { path += [item, 0] }
            // Down to the first text node (e.g. table → row → cell → paragraph).
            path = document.textPath(from: path)
            if let node = node(at: path) {
                activate(NodeRef(path: path, node: node), node: node)
                if let typed = DebugLaunch.typeText {
                    try? await dependencies.clock.sleep(for: .milliseconds(300))
                    activeText.append(AttributedString(typed))
                    activeTextChanged()
                }
            }
        }
    }
    #endif
}

extension DocumentModel: EngineConnectionOwner {
    func connectionSent(_ document: PMNode) {
        loadedDocument = nil
        adopt(document)
    }

    func connectionWritesInput() async {
        await heldKeys.typed()
        // The engine takes its time: what still waits is saved with the line, not lost.
        typeHeldKeys()
        await flush()
    }

    var connectionHasInput: Bool { !session.overrides.isEmpty || typingSwitches > 0 }

    func connectionEndsEditing() {
        if editsInSheet, let active, let base = session.base { lineBehindSheet = (active.ref, base, cursorOffset()) }
        deactivate()
    }

    func connectionKeepsInput() {
        session.keepInput()
    }

    func connectionShowsLoaded() {
        if let loadedDocument { document = withOverrides(loadedDocument) }
    }

    func connectionSays(_ message: String?) {
        errorMessage = message
    }

    func connectionHeld(_ hold: EngineHold) {
        heldChanges = hold
    }
}

extension DocumentModel: ActiveTextSessionOwner {
    func sessionReports(_ result: EngineResult) -> Bool {
        report(result)
    }

    func sessionShowsInput() {
        document = withOverrides(document)
    }

    func sessionShowsEngineDocument() {
        if let engineDocument { adopt(engineDocument) }
    }
}
