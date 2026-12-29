import Foundation
import DocmostKit

/// The page's title as typed in its header (`PageView`), and a title the server didn't get yet (`UnsentTitle`), shown
/// with a note until it goes out.
@MainActor
@Observable
final class PageTitleEdit {
    /// The title field's text.
    var text = ""
    /// The text it was last given to show, or saved.
    private var shown = ""
    /// Whether the person changed it since.
    var isTyped: Bool { text != shown }
    /// A title the server didn't get yet.
    private(set) var unsent: String?
    /// Title whose save is running: a focus loss right after leaving the page would send it a second time.
    private var saving: String?
    /// The saves, one after another: one that hangs (up to the request's timeout) and then fails would otherwise come
    /// back over a newer title that went out meanwhile.
    @ObservationIgnored private var queue: Task<Void, Never>?
    /// The text being typed that the device holds (`hold`).
    @ObservationIgnored private var held: (id: UUID, pageId: String, store: UnsentStore)?
    /// Counts the saves: only the newest says how it went (`unsent`, a report) and ends `saving`.
    @ObservationIgnored private var latest = 0

    /// The page's title, or the one on its way to it or waiting to go; not while one is being typed. A page that loads
    /// again while a rename is on its way (an icon set meanwhile) still has the older title: shown, a focus loss would
    /// send it over the rename. `typing`: the cursor is in the field, which still takes a newer title until it is typed
    /// in; left unchanged, it sent the older one over it.
    func show(_ page: Page, typing: Bool) {
        show(saving ?? unsent ?? page.title ?? "", typing: typing)
    }

    private func show(_ title: String, typing: Bool) {
        guard !typing || !isTyped else { return }
        // Saved while still being typed (the app went to the background), it comes back trimmed: the space just typed stays.
        guard !typing || title != text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        text = title
        shown = title
    }

    /// Return in the field (it takes it as a line break, being vertical) ends the title (`SingleLineInput`): a pasted
    /// title's line breaks become spaces, a stored one stays. `old`: the text before this change. Returns whether the
    /// input ends, so the field gives up focus.
    func takeReturn(after old: String) -> Bool {
        guard let taken = SingleLineInput.taking(text, after: old) else { return false }
        text = taken.text
        return taken.endsInput
    }

    /// Holds the title on the device as the app leaves the front while it is typed (`HeldInput`). Not an emptied one:
    /// someone types it anew.
    func hold(_ page: Page, in pageSession: ReadySession, session: AppSession) -> Task<Void, Never>? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTyped, !trimmed.isEmpty, needsSave(trimmed, of: page) else { return nil }
        held = (UUID(), page.id, pageSession.unsentChanges)
        let id = page.id, title = UnsentTitle(title: trimmed, spaceId: page.spaceId)
        return session.unsentEdits.hold(in: pageSession.unsentChanges) { $0.titles[id] = title }
    }

    /// The app is back, or the title waits for the server or reached it (`commit`), or it needs no save. By what was held:
    /// the page may be gone by then.
    @discardableResult
    func dropHeld(session: AppSession) -> Task<Void, Never>? {
        guard let held else { return nil }
        self.held = nil
        return session.unsentEdits.hold(in: held.store) { [id = held.pageId] in $0.titles[id] = nil }
    }

    /// The loaded title goes again while a newer one is on its way or waits on the device: typed back, it must come
    /// after that one, or the newer one goes out over it later.
    private func needsSave(_ title: String, of page: Page) -> Bool {
        (title != (page.title ?? "") || saving != nil || unsent != nil) && title != saving
    }

    /// Saves the typed title in `pageSession`, the session the page loaded in; reads its values before the task starts,
    /// so it also works from `onDisappear`. One the server doesn't get (offline, unreachable) stays on the device and
    /// goes out later (`AppSession.sendUnsentTitles`). Kept before it is sent, so it survives the app ending in the
    /// background meanwhile; it goes once sent. Sent after the titles saved before it, as typed. `sent` runs on its own
    /// once the server has it, `report` says what failed.
    @discardableResult
    func commit(_ page: Page, in pageSession: ReadySession, session: AppSession, changes: ContentChanges,
                sent: @escaping () async -> Void, report: @escaping (String) -> Void) -> Task<Void, Never>? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needsSave(trimmed, of: page) else {
            dropHeld(session: session)
            return nil
        }
        // Only what is held now: a slow save's end would drop what was typed since.
        let heldNow = held?.id
        func dropHeldNow() async {
            if let heldNow, heldNow == held?.id { await dropHeld(session: session)?.value }
        }
        // Its session ended (401) or a link switched servers: the title waits for the next sign-in there, like the text.
        guard session.isStillCurrent(pageSession) else {
            return Task {
                if await session.keepUnsentTitle(trimmed, pageId: page.id, spaceId: page.spaceId, in: pageSession.unsentChanges) {
                    await dropHeldNow()
                }
            }
        }
        saving = trimmed
        shown = text
        latest += 1
        let id = latest
        let previous = queue
        let task = Task {
            // Replaces an older kept title, which then can't overwrite this one. At once, not after the older title's
            // request, which may take until its timeout.
            let kept = await session.keepUnsentTitle(trimmed, pageId: page.id, spaceId: page.spaceId, in: pageSession.unsentChanges)
            // Before it is sent: held on, the app's next run could send it once more, over a later rename.
            if kept { await dropHeldNow() }
            await previous?.value
            do {
                // With the page's session: a switch while the title was kept would take it to the other server.
                _ = try await session.send(Endpoints.Pages.update(pageId: page.id, title: trimmed), on: pageSession)
                // From the store it was kept in: a sign-out or switch meanwhile left it there, to go out again later
                // over a newer rename.
                await session.forgetUnsentTitle(pageId: page.id, title: trimmed, in: pageSession.unsentChanges)
                await dropHeldNow()
                changes.pageChanged(in: page.spaceId)
                // Unless a newer title waits to go: the page loads again with that one.
                if id == latest {
                    unsent = nil
                    // The response lacks permissions and space info, so the page loads again instead of taking it; on
                    // its own, so a background task doesn't wait for it.
                    Task { await sent() }
                }
            } catch where UnsentChanges.isFinal(error) {
                await session.forgetUnsentTitle(pageId: page.id, title: trimmed, in: pageSession.unsentChanges)
                await dropHeldNow()
                if id == latest { report(error.userMessage) }
            } catch where kept {
                // Only while it still waits: the app sends kept titles when the network returns, maybe while this
                // request hung, and another window's newer title replaces it.
                let waits = await session.unsentTitle(pageId: page.id, in: pageSession.unsentChanges) == trimmed
                if id == latest {
                    unsent = waits ? trimmed : nil
                    if waits { report(String(localized: "The title goes to the server once it can be reached.")) }
                }
            } catch {
                if id == latest { report(String(localized: "Title not saved: \(error.userMessage)")) }
            }
            if id == latest { saving = nil }
        }
        queue = task
        return task
    }

    /// Shows the page's kept title, and sends it right away if the server answers again. Returns whether it went out, now
    /// or meanwhile with the app's own send: the page then loads again, with it. `consented`: the lock the person chose to
    /// edit the page through, if any; a verified page's title waits for it (`AppSession.sendUnsentTitles`).
    func showUnsent(of page: Page?, consented: PageVerification.Lock?, typing: () -> Bool, isOffline: () -> Bool,
                    session: AppSession, changes: ContentChanges, report: (String) -> Void) async -> Bool {
        guard let page, let kept = await session.unsentTitle(pageId: page.id) else {
            // Shown as waiting until now, it is still the field's text: left there, it went out again over a later rename.
            defer { unsent = nil }
            return unsent != nil
        }
        unsent = kept
        show(kept, typing: typing())
        guard !isOffline() else { return false }
        let sent = await session.sendUnsentTitles(consented: consented.map { [page.id: $0] } ?? [:])
        // Every kept title goes, not only this page's: one change for all their spaces, or views see only the last one.
        changes.pagesChanged(in: sent.spaces)
        if let notice = UnsentEdits.DroppedChange.notice(for: sent.dropped) { report(notice) }
        guard await session.unsentTitle(pageId: page.id) == nil else { return false }
        unsent = nil
        return true
    }
}
