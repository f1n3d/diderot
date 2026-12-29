import Foundation
import DocmostKit

/// Page titles and database fields the server didn't get, kept in a session's unsent changes (`UnsentChanges`) until it
/// answers: `AppSession` sends them going online, back in the app and opening a page. The last save wins, as typing on
/// the web does.
@MainActor
final class UnsentEdits {
    /// A kept title or field that can never go (`UnsentChanges.isFinal`), dropped by `sendTitles` or `sendCells`: `name`
    /// is what the user typed.
    struct DroppedChange: Sendable {
        let name: String
        let reason: String

        /// The notice for changes dropped: the page or entry was deleted, access to it removed or the input refused, and
        /// the user expects them saved.
        static func notice(for dropped: [DroppedChange]) -> String? {
            guard let first = dropped.first else { return nil }
            return dropped.count == 1
                ? String(localized: "“\(first.name)” not saved: \(first.reason)")
                : String(localized: "\(dropped.count) changes not saved, among them “\(first.name)”: \(first.reason)")
        }
    }

    /// A kept title that waits: its page is verified or approved, and a rename would take that back
    /// (`AppSession.sendUnsentTitles`). It stays for "Edit" on the page.
    struct WaitsForEdit: Error {}

    /// One send of titles, and one of fields, at a time. One asked for meanwhile goes after it, with what is kept by then,
    /// and isn't dropped: a page's own send carries "Edit" for its verified page, which the app's send skips, and tells the
    /// page afterwards whether its title still waits.
    private var isSendingTitles = false
    private var isSendingCells = false
    private var waitingForTitles: [CheckedContinuation<Void, Never>] = []
    private var waitingForCells: [CheckedContinuation<Void, Never>] = []
    /// The fields (`UnsentCell.id`) whose own save is out: kept already, `sendCells` leaves them to it. Sent twice, the
    /// slower request could overwrite a correction that went out after the faster one.
    /// Also the one still being typed in, kept as the app left the front (`BaseModel.holdInput`).
    var cellsBeingSaved: Set<UUID> = []
    /// The pages whose title is still being typed, kept as the app left the front (`PageTitleEdit.hold`): `sendTitles`
    /// leaves it, or half a title would show for everyone as the app is back.
    var titlesBeingTyped: Set<String> = []

    /// Keeps a page title for `sendTitles`. False if it couldn't be kept (the kept titles can't be read, or not written):
    /// then nothing may promise it a later try.
    static func keepTitle(_ title: String, pageId: String, spaceId: String?, in store: UnsentStore) async -> Bool {
        do {
            // In one step: a title kept or sent meanwhile (another window) isn't lost.
            try await store.update([String: UnsentTitle].self, key: CacheKey.unsentTitles, initial: [:]) {
                $0[pageId] = UnsentTitle(title: title, spaceId: spaceId)
            }
            return true
        } catch {
            AppLog.session.error("Title not kept: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// The page's kept title, if it still waits for the server.
    static func title(pageId: String, in store: UnsentStore) async -> String? {
        (try? await store.read([String: UnsentTitle].self, key: CacheKey.unsentTitles))?[pageId]?.title
    }

    /// Drops the page's kept title: it, or a newer one, reached the server. With `title`, only while it is still that one:
    /// a newer title kept meanwhile stays.
    static func forgetTitle(pageId: String, title: String?, in store: UnsentStore) async {
        do {
            try await store.update([String: UnsentTitle].self, key: CacheKey.unsentTitles, initial: [:]) { titles in
                if let kept = titles[pageId], title == nil || kept.title == title { titles[pageId] = nil }
            }
        } catch {
            AppLog.session.error("Kept title not dropped: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Sends the titles kept in `store` with `send` (page id, title). Returns the spaces whose pages got theirs, and the
    /// titles that can never go, which it dropped; after another error the rest waits for the next try.
    func sendTitles(in store: UnsentStore, send: (String, String) async throws -> Void) async -> (spaces: [String], dropped: [DroppedChange]) {
        while isSendingTitles { await withCheckedContinuation { waitingForTitles.append($0) } }
        isSendingTitles = true
        defer {
            isSendingTitles = false
            Self.resume(&waitingForTitles)
        }
        let titles: [String: UnsentTitle]
        do {
            titles = try await store.read([String: UnsentTitle].self, key: CacheKey.unsentTitles) ?? [:]
        } catch {
            AppLog.session.error("Kept titles unreadable: \(error.localizedDescription, privacy: .public)")
            return ([], [])
        }
        var spaces: [String] = [], dropped: [DroppedChange] = []
        for (pageId, kept) in titles {
            // A newer title saved meanwhile replaced or dropped this one.
            guard !titlesBeingTyped.contains(pageId),
                  (try? await store.read([String: UnsentTitle].self, key: CacheKey.unsentTitles))?[pageId]?.title == kept.title
            else { continue }
            do {
                try await send(pageId, kept.title)
                if let spaceId = kept.spaceId { spaces.append(spaceId) }
            } catch is WaitsForEdit {
                continue
            } catch let error where UnsentChanges.isFinal(error) {
                AppLog.session.error("Kept title dropped: \(error.userMessage, privacy: .public)")
                dropped.append(DroppedChange(name: kept.title, reason: error.userMessage))
            } catch {
                break
            }
            // A title kept for the page meanwhile stays.
            try? await store.update([String: UnsentTitle].self, key: CacheKey.unsentTitles, initial: [:]) { titles in
                if titles[pageId]?.title == kept.title { titles[pageId] = nil }
            }
        }
        return (spaces, dropped)
    }

    /// Sends the database fields kept in `store` (`UnsentCell`) with `send`, as `sendTitles` does titles. Returns the ones
    /// that can never go (entry deleted, access gone, value refused), which it dropped.
    func sendCells(in store: UnsentStore, send: (UnsentCell) async throws -> Void) async -> [DroppedChange] {
        while isSendingCells { await withCheckedContinuation { waitingForCells.append($0) } }
        isSendingCells = true
        defer {
            isSendingCells = false
            Self.resume(&waitingForCells)
        }
        let cells: [String: UnsentCell]
        do {
            cells = try await store.read([String: UnsentCell].self, key: CacheKey.unsentCells) ?? [:]
        } catch {
            AppLog.session.error("Kept fields unreadable: \(error.localizedDescription, privacy: .public)")
            return []
        }
        var dropped: [DroppedChange] = []
        for (key, kept) in cells {
            // A newer input saved or kept meanwhile replaced or dropped this one.
            guard kept.id.map(cellsBeingSaved.contains) != true,
                  (try? await store.read([String: UnsentCell].self, key: CacheKey.unsentCells))?[key] == kept
            else { continue }
            do {
                try await send(kept)
            } catch let error where UnsentChanges.isFinal(error) {
                AppLog.session.error("Kept field dropped: \(error.userMessage, privacy: .public)")
                dropped.append(DroppedChange(name: kept.typed.isEmpty ? kept.propertyName : kept.typed, reason: error.userMessage))
            } catch APIError.server(status: 400, _) {
                // Docmost's answer to a value it refuses names no status (BACKLOG.md, "Databases"): this field waits on,
                // the others go. They stayed on the device behind it.
                continue
            } catch {
                break
            }
            try? await store.update([String: UnsentCell].self, key: CacheKey.unsentCells, initial: [:]) { cells in
                if cells[key] == kept { cells[key] = nil }
            }
        }
        return dropped
    }

    /// Lets the sends that waited go on; the first takes the next turn, the others wait for it.
    private static func resume(_ waiting: inout [CheckedContinuation<Void, Never>]) {
        let resumed = waiting
        waiting = []
        for continuation in resumed { continuation.resume() }
    }
}
