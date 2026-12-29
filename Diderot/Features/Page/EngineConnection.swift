import Foundation
import Observation
import DocmostKit

/// What the page's engine connection needs from the page it serves (`DocumentModel`).
@MainActor
protocol EngineConnectionOwner: AnyObject {
    /// What the page needs from outside it, read when used: tests change it after the page is made.
    var dependencies: DocumentModel.Dependencies { get }
    /// A document the engine sent while opening or live: the page shows it.
    func connectionSent(_ document: PMNode)
    /// The input still waiting for its save goes in: before the engine closes or keeps the unsent changes.
    func connectionWritesInput() async
    /// Whether typed input is still on its way to the engine, which counts it as a change once it has it.
    var connectionHasInput: Bool { get }
    /// Editing ends, its input saved: the page leaves or may no longer be edited.
    func connectionEndsEditing()
    /// The engine ended or stopped: the active block's input it hadn't saved goes in once it is back.
    func connectionKeepsInput()
    /// The engine can't take the page: it shows what was loaded last (`DocumentModel.loaded`).
    func connectionShowsLoaded()
    /// The page's message about the connection; nil takes it away.
    func connectionSays(_ message: String?)
    /// A connect holds the page's changes (`DocumentEngine.holdsChanges`): the page asks for its verification, then lets
    /// them go (`release`).
    func connectionHeld(_ hold: EngineHold)
}

/// The page's engine from opening to closing (code review S2): where it is, why the page is read-only, opening and closing
/// one after the other, keeping the changes the server hasn't confirmed on the device, the uploads that keep it open, and
/// what follows when it fails or its web process ends. The page (`DocumentModel`) shows the engine's documents and edits
/// through it; this decides when it can.
@MainActor
@Observable
final class EngineConnection {
    /// Where the page's engine is: opening until its first document (from the start: it opens when the page appears),
    /// live from then on, closing from `suspend` until it is closed. Documents count while it opens or is live: one still
    /// on its way after `suspend`, or the closing engine's last, used to make the page live again, editable while its
    /// engine closed.
    enum Lifecycle {
        case closed, opening, live, closing
    }

    let engine: (any DocumentEngine)?
    @ObservationIgnored weak var owner: (any EngineConnectionOwner)?
    private(set) var lifecycle = Lifecycle.closed
    var isLive: Bool { lifecycle == .live }
    private(set) var readOnlyReason: DocumentModel.ReadOnlyReason?
    /// Uploads running for this page (`DocumentModel.upload`); the page shows "Uploading…", and `leave` keeps its engine
    /// open for them.
    private(set) var uploads = 0
    /// Why the engine couldn't keep the unsent changes on the device (a full disk), until a later save keeps them.
    private(set) var unsentNotKept: String?
    /// The page's banner for it, while the server hasn't confirmed every change: once it has, nothing is at risk.
    var unsentWarning: String? { hasUnconfirmedChanges ? unsentNotKept : nil }
    /// The server hasn't confirmed every change (`DocumentEngine.unconfirmedChanges`).
    var hasUnconfirmedChanges: Bool { (engine?.unconfirmedChanges ?? 0) > 0 }

    private let page: Page
    /// Serializes engine open/close: leaving while it opens (or returning while it closes) never leaves it half-open.
    @ObservationIgnored private var engineStep: Task<Void, Never>?
    /// The last close of each page on its way: the page opened again has a connection and engine of its own, which wait
    /// for it (`resume`). Beside it, the new engine missed the changes that close kept, and dropped them with its own.
    private static var closes: [PageKey: Task<Void, Never>] = [:]

    private struct PageKey: Hashable {
        let owner: LiveDocuments.Owner
        let pageId: String
    }

    private var pageKey: PageKey? {
        owner?.dependencies.liveOwner.map { PageKey(owner: $0, pageId: page.id) }
    }
    @ObservationIgnored private var unsentSave: Task<Void, Never>?
    /// `suspend` calls whose close is still to come: the page stays closing until the last one is done, and an open
    /// queued between them doesn't make it live.
    @ObservationIgnored private var pendingCloses = 0
    /// The page left while uploads ran (`leave`): the last one to end closes the engine.
    @ObservationIgnored private var suspendsAfterUploads = false
    /// Pages left with changes made here (`leave`): what the closing engine keeps waits on the device until the page opens
    /// again, which the whole app says (`stop`). Shared like `closes`: open again already, there is nothing to say.
    private static var leftWithChanges: Set<PageKey> = []
    /// Something was changed here that the server hadn't confirmed a moment later (`documentShown`). Not the engine's count
    /// alone: each connect's sync counts as a change until the server answers, also on a page only read.
    @ObservationIgnored private var hasOwnChanges = false
    /// The engine kept unsent changes, as far as the last save of them says.
    @ObservationIgnored private var keptUnsent = false
    /// The title as the page was left: it may have got another one since it opened.
    @ObservationIgnored private var leftTitle: String?
    /// The engine was opened again after an error (`EngineFailure.engineError`); another one leaves the page read-only.
    @ObservationIgnored private var restartedAfterError = false
    /// The engine closed the page for content it can't take, since it was opened last.
    @ObservationIgnored private(set) var refusedContent = false
    /// The open engine's last document and when it came, for `LiveDocuments` where a failed engine gives none.
    @ObservationIgnored private var lastSent: (document: PMNode, date: Date)?

    init(page: Page, engine: (any DocumentEngine)?, readOnlyReason: DocumentModel.ReadOnlyReason?) {
        self.page = page
        self.engine = engine
        self.readOnlyReason = readOnlyReason
        if engine != nil { lifecycle = .opening }
        // A page that is gone does nothing (`serves`): a close still on its way keeps the connection.
        engine?.onDocument = { [weak self] document in if let self, serves { engineSent(document) } }
        engine?.onUnsentChangesKept = { [weak self] error in if let self, serves { unsentChangesKept(error) } }
        engine?.onFailure = { [weak self] failure in if let self, serves { failed(failure) } }
        engine?.onTerminated = { [weak self] in if let self, serves { terminated() } }
        engine?.onHeld = { [weak self] hold in if let self, serves { owner?.connectionHeld(hold) } }
    }

    /// The page this serves is still there.
    private var serves: Bool { owner != nil }

    /// The page's title in the app's notices, which outlive it.
    var noticeTitle: String {
        [leftTitle, page.title].compactMap(\.self).first { !$0.isEmpty } ?? String(localized: "Untitled")
    }

    /// Opens the engine unless it is open: when the page appears, after `suspend`, and to retry a failed start.
    func resume() {
        // Opening and closing keep their page until done, as the page's own tasks did (`stop` writes its input and stores
        // its document); the unsent changes' save needs only the engine.
        let owner = self.owner
        suspendsAfterUploads = false
        // Back on the page, its reopened engine sends what the close still on its way keeps.
        // Opened offline, it has no engine and sends nothing.
        if engine != nil, let pageKey { Self.leftWithChanges.remove(pageKey) }
        let previous = engineStep, lastClose = pageKey.flatMap { Self.closes[$0] }
        engineStep = Task {
            await previous?.value
            await lastClose?.value
            guard let engine, engine.status == .idle || readOnlyReason == .notConnected else { return }
            // A refused live connection leaves the engine open with changes the server never confirmed (e.g. made
            // offline): closed as leaving does, it keeps them for the reopened engine to send.
            if engine.status != .idle { await stop(owner) }
            // Read-only until the reopened engine sends its document, even if one arrived while it was closing. Still
            // closing if the page left meanwhile: that `suspend` closes it after this open.
            if pendingCloses == 0 { lifecycle = .opening }
            refusedContent = false
            if readOnlyReason == .notConnected {
                readOnlyReason = nil
                owner?.connectionSays(nil)
            }
            do {
                try await engine.open(pageId: page.id)
            } catch {
                if lifecycle == .opening { lifecycle = .closed }
                readOnlyReason = .notConnected
                owner?.connectionSays(error.userMessage)
            }
        }
    }

    /// The page left the screen (closed, under a pushed page, tab switch). An upload still running goes into this page, so
    /// the engine stays open until the last one is in; otherwise as `suspend`.
    func leave(title: String? = nil) {
        leftTitle = title
        guard uploads > 0 else {
            // Not on a page that is read-only by now: opening it again may not send them. Nor after uploads (below): it
            // would cover their errors. Also while the engine starts again, after an error offline.
            if hasOwnChanges || owner?.connectionHasInput == true, readOnlyReason == nil, let pageKey {
                Self.leftWithChanges.insert(pageKey)
            }
            suspend()
            return
        }
        owner?.connectionEndsEditing()
        suspendsAfterUploads = true
    }

    /// Read-only until `resume` reopens the engine.
    @discardableResult
    func suspend() -> Task<Void, Never> {
        let owner = self.owner
        // Commits pending input in a task queued ahead of the stop below, so the stored document includes it.
        owner?.connectionEndsEditing()
        unsentSave?.cancel()
        unsentSave = nil
        // What the closing engine can't keep goes to the whole app (`unsentChangesKept`); the reopened one starts afresh.
        unsentNotKept = nil
        lifecycle = .closing
        pendingCloses += 1
        let previous = engineStep, key = pageKey, lastClose = key.flatMap { Self.closes[$0] }
        let step = Task {
            await previous?.value
            await lastClose?.value
            await stop(owner)
            pendingCloses -= 1
            if pendingCloses == 0 { lifecycle = .closed }
        }
        engineStep = step
        if let key {
            Self.closes[key] = step
            Task {
                await step.value
                if Self.closes[key] == step { Self.closes[key] = nil }
            }
        }
        return step
    }

    /// The app went to the background: keeps unsent changes as leaving the page would, with pending input.
    func saveUnsentChanges() async {
        guard let engine, isLive else { return }
        await owner?.connectionWritesInput()
        // Queued like the scheduled save: the app saves when it becomes inactive and again in the background, and side
        // by side one save's late write of the document could land after the other found everything confirmed and
        // dropped what was kept.
        let previous = engineStep
        let step = Task {
            await previous?.value
            // A close queued meanwhile kept them.
            guard isLive else { return }
            await engine.saveUnsentChanges()
        }
        engineStep = step
        await step.value
    }

    /// The page showed a document of the engine. Every local change brings one, also those that bypass the page's saves
    /// (inserts, moves, undo), and the engine counts it as unconfirmed before.
    func documentShown() {
        guard let engine, engine.unconfirmedChanges > 0 else { return }
        hasOwnChanges = true
        scheduleUnsentSave()
    }

    /// The page's changes may go out on `hold`'s connect (`DocumentEngine.release`); a later connect holds again.
    func release(_ hold: EngineHold) {
        guard let engine else { return }
        Task { await engine.release(hold) }
    }

    /// An upload for this page started (`DocumentModel.upload`).
    func uploadStarted() {
        uploads += 1
    }

    /// An upload ended: after the last one, a page that left while they ran closes its engine.
    func uploadEnded() {
        uploads -= 1
        if uploads == 0, suspendsAfterUploads {
            suspendsAfterUploads = false
            suspend()
        }
    }

    /// Keeps changes the server hasn't confirmed as leaving the page does, 2 s after the first one not kept yet: until
    /// then they lived only in the engine's web process, gone if the app crashed or was swiped away. Later changes don't
    /// push it back, the save takes them along: pushed back by each, typing on with pauses under 2 s kept nothing until a
    /// longer pause. Keyed to the engine's status before, it missed a connection that died without notice: until the
    /// engine noticed (after 30 s), the page said "Saved" and kept nothing.
    private func scheduleUnsentSave() {
        guard unsentSave == nil, let clock = owner?.dependencies.clock else { return }
        unsentSave = Task { [weak self] in
            try? await clock.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            // A change from here on schedules the next save.
            unsentSave = nil
            guard serves else { return }
            // Queued like opening and closing: beside a close, an older state could be kept after it.
            let previous = engineStep
            engineStep = Task {
                await previous?.value
                guard self.isLive, let engine = self.engine else { return }
                guard engine.unconfirmedChanges > 0 else {
                    self.hasOwnChanges = false
                    return
                }
                await engine.saveUnsentChanges()
            }
        }
    }

    /// A save of the unsent changes ended (`DocumentEngine.onUnsentChangesKept`). The page on screen says so in its
    /// banner until a save keeps them; one that left (its engine closing) tells the whole app, as it shows nothing more.
    private func unsentChangesKept(_ error: (any Error)?) {
        guard let error else {
            unsentNotKept = nil
            keptUnsent = true
            return
        }
        if lifecycle == .closing || lifecycle == .closed {
            owner?.dependencies.postAppNotice?(UnsentChanges.mayBeLostNotice(title: noticeTitle, error))
        } else {
            unsentNotKept = UnsentChanges.notKeptWarning(error)
        }
    }

    /// A document the engine sent (`onDocument`); the first one after opening makes the page live.
    private func engineSent(_ incoming: PMNode) {
        guard lifecycle == .opening || lifecycle == .live else { return }
        lifecycle = .live
        lastSent = (incoming, .now)
        owner?.connectionSent(incoming)
    }

    /// The engine failed (`onFailure`).
    private func failed(_ failure: EngineFailure) {
        switch failure {
        // Like a failed start: read-only, and `resume` tries again. The engine says so only before it binds its editor,
        // so never once the page is live.
        case .unsupportedContent:
            // Input the engine hadn't taken goes in once it is back, as after an error.
            owner?.connectionKeepsInput()
            owner?.connectionEndsEditing()
            readOnlyReason = .notConnected
            refusedContent = true
            owner?.connectionShowsLoaded()
            owner?.connectionSays(String(localized: "This page has content that this version of the app can't edit yet. You can edit it in the web editor."))
        case .connectionRefused:
            readOnlyReason = .notConnected
            owner?.connectionSays(String(localized: "The server refused the live connection. The page is read-only."))
        // The engine stays connected, so others' edits keep showing. What the server didn't take stays in the unsent
        // changes, which the page's next open sends: they count once the user may edit again.
        case .readOnly:
            owner?.connectionEndsEditing()
            readOnlyReason = .noPermission
            owner?.connectionSays(String(localized: "You can no longer edit this page. Changes the server didn't take stay on this device until you can edit it again."))
        // As after a web process that ended, once per page: a reopened engine binds the shared document afresh, and
        // input it hadn't saved goes in once it is back. Again, or before the page was live: read-only until `resume`.
        // Content that stopped fitting opens it each time: only a change from elsewhere brings that.
        case .engineError, .contentStoppedFitting:
            owner?.connectionKeepsInput()
            if isLive, failure == .contentStoppedFitting || !restartedAfterError {
                if failure == .engineError { restartedAfterError = true }
                restart()
            } else if failure == .contentStoppedFitting {
                // Between binding the page and its first document: opened again, it would say so itself.
                failed(.unsupportedContent)
            } else {
                owner?.connectionEndsEditing()
                // It closed itself.
                if lifecycle != .closing { lifecycle = .closed }
                readOnlyReason = .notConnected
                owner?.connectionSays(String(localized: "The editor stopped after an error. The page is read-only; pull down to try again."))
            }
        }
    }

    /// The engine's web process ended (`onTerminated`). It restarts only if live: a page that left reopens on return; one
    /// still opening tries again when the app becomes active (or on refresh). Input the engine hadn't saved yet goes in
    /// once it is back.
    private func terminated() {
        owner?.connectionKeepsInput()
        guard isLive else {
            if lifecycle == .opening { lifecycle = .closed }
            return
        }
        restart()
    }

    /// Closes the live engine and opens it again, after an error or a web process that ended. A page that left during an
    /// upload stays left: `resume` is for a page that appeared, and the engine stayed open off-screen after the upload.
    private func restart() {
        let leaving = suspendsAfterUploads
        suspend()
        resume()
        suspendsAfterUploads = leaving
    }

    private func stop(_ owner: (any EngineConnectionOwner)?) async {
        await owner?.connectionWritesInput()
        if let engine {
            // None before the engine's first document (after the sync): its empty editor would hide the page.
            if let liveOwner = owner?.dependencies.liveOwner,
               let (latest, date) = await engine.currentDocument().map({ ($0, Date.now) }) ?? lastSent {
                LiveDocuments.store(latest, for: page.id, owner: liveOwner, at: date)
            }
            lastSent = nil
            keptUnsent = false
            await engine.close()
            hasOwnChanges = keptUnsent
            // Said nowhere before, they seemed sent. Only here: a save before it doesn't know yet what the close still gets
            // confirmed.
            if let key = pageKey, Self.leftWithChanges.remove(key) != nil, keptUnsent {
                owner?.dependencies.postAppNotice?(UnsentChanges.waitsNotice(title: noticeTitle))
            }
        }
    }
}
