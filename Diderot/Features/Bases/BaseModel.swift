import Foundation
import Observation
import DocmostKit

/// Loaded rows of a table or kanban column, with the cursor to load more.
nonisolated struct BaseRowList: Codable, Sendable, Equatable {
    var rows: [BaseRow] = []
    var cursor: String?
    var hasMore = false
}

/// Column of a kanban board: one choice of the grouping property, or "No value".
nonisolated struct BaseKanbanColumn: Identifiable, Codable, Sendable, Equatable {
    static let noValueId = "__no_value"

    let id: String
    /// `nil` for the "No value" column.
    let name: String?
    let color: String?
    var list = BaseRowList()

    var isNoValue: Bool { id == Self.noValueId }
}

/// Loaded rows of a calendar's window (Docmost 0.98) and what the server said of them.
nonisolated struct BaseCalendarList: Codable, Sendable, Equatable {
    /// The first day of the window the rows are of, `YYYY-MM-DD`; nil before an answer.
    var from: String?
    var rows: [BaseRow] = []
    /// How many rows the window has: more than were loaded when `truncated`.
    var total = 0
    var truncated = false
    /// The time zone the server read the dates in.
    var timeZone: String?
}

/// View state for the offline cache.
nonisolated struct BaseViewSnapshot: Codable, Sendable {
    var table: BaseRowList?
    var columns: [BaseKanbanColumn]?
    /// A calendar's last window.
    var calendar: BaseCalendarList?
    var users: [String: UserRef]
    var pages: [String: PageRef]
}

/// Database (base) of a page: schema, selected view and its rows; loads the cache first, then the server. Requests
/// carry the view's filter (table requests also its sorts); each kanban column is queried separately (web parity), a
/// calendar its month's window.
@MainActor
@Observable
final class BaseModel {
    let pageId: String
    private(set) var state: LoadState<Base> = .idle
    private(set) var selectedViewId: String?
    private(set) var table = BaseRowList()
    private(set) var columns: [BaseKanbanColumn] = []
    private(set) var calendar = BaseCalendarList()
    /// The day each calendar view shows, chosen in this visit (`calendarDay`).
    private var calendarDays: [String: CalendarDay] = [:]
    /// Rows outside what the view shows: board rows edited into a hidden column (or one added since loading), and an
    /// entry opened from a link that the table's loaded rows or filter leave out. Their open detail sheet keeps them.
    private var offBoardRows: [String: BaseRow] = [:]
    /// The column a card was in when it got an option the board has no column for yet, by "rowId/option" (`place`).
    @ObservationIgnored private var keptColumns: [String: String] = [:]
    /// The entry whose detail sheet is open, set by the sheet: a load whose rows leave it out keeps it (`replaceRows`).
    @ObservationIgnored var openRowId: String?
    private(set) var users: [String: UserRef] = [:]
    private(set) var pages: [String: PageRef] = [:]
    private(set) var isLoadingRows = false
    /// Load failure while no rows are shown; with rows visible it shows as a toast instead.
    private(set) var rowsError: (any Error)?
    private(set) var isUploading = false
    /// Most recently created row; table and board scroll to it.
    private(set) var lastCreatedRowId: String?
    /// Toast: failed writes, confirmations ("Link copied"), input and file errors.
    var toast: String?
    @ObservationIgnored private unowned let session: AppSession
    /// "Load More" requests on their way, by list (`listKey`) and the cursor they continue from: a list loaded anew
    /// meanwhile goes on from its own cursor at once.
    @ObservationIgnored private var loadingMore: Set<String> = []
    /// Lists (`listKey`) whose next page failed: their end shows "Try Again" until they load anew, as nothing else asks
    /// again.
    private var failedMore: Set<String> = []
    /// Writes run one at a time so the server applies them in input order.
    @ObservationIgnored private var writeQueue: Task<Void, Never>?
    /// Pending changes and their rows' last confirmed state, so a response can't overwrite later changes already shown.
    @ObservationIgnored private var pending = PendingRowChanges()
    /// Rows deleted, or whose delete waits in the write queue: an earlier change's response, a load (also one the
    /// server answered before the delete) or a view's offline copy doesn't bring them back.
    @ObservationIgnored private var deletedRowIds: Set<String> = []
    /// The rows whose delete is on its way, as they come back should it fail: a write answered meanwhile changes them.
    @ObservationIgnored private var rowsBeingDeleted: [String: BaseRow] = [:]
    /// Rows a write saved while a load ran: an answer the server gave before the write doesn't revert them.
    @ObservationIgnored private var savedDuringLoad: [String: BaseRow] = [:]
    /// Rows created while a load ran, by the view they were made in: an answer the server gave before them keeps them.
    @ObservationIgnored private var createdDuringLoad: [(viewId: String?, row: BaseRow)] = []
    @ObservationIgnored private var runningLoads = 0
    /// Counts row loads started: only the newest one's end hides the spinner (a month stepped past hid it with its
    /// dropped answer while the month shown still loaded).
    @ObservationIgnored private var startedLoads = 0
    /// Set by the screen. Offline the database is read-only, as pages are: a save would fail at once.
    var isOffline = false
    /// The rows shown are the server's answer, not the device's saved copy or what a failed load left.
    @ObservationIgnored private var showsServerRows = false
    /// Text a failed save didn't get to the server, by "rowId/propertyId": its field shows it again, not the old value.
    /// Unless the server refused it for good, it is also kept for the server (`UnsentCell`), which this restores at the
    /// first load.
    private(set) var unsavedDrafts: [String: String] = [:]
    /// The drafts the device keeps for the server (`UnsentCell`). One it no longer keeps went to the server meanwhile, or
    /// was dropped for good (`UnsentEdits.sendCells`): it doesn't go out again, and shows until its row is loaded anew.
    @ObservationIgnored private var keptDraftKeys: Set<String> = []
    /// The fields `holdInput` holds (`UnsentCell.id`), by "rowId/propertyId".
    @ObservationIgnored private var heldInputs: [String: UUID] = [:]
    /// The sign-in this database was opened with. Its requests and cache stay with it: after a switch or sign-out a
    /// queued write doesn't reach the new server, and a late answer doesn't go into its cache.
    @ObservationIgnored private let owner: ReadySession?

    /// The server this database was opened on; its file uploads are staged in that server's folder (`UploadFile`).
    var serverURL: URL? { owner?.server.url }

    /// Docmost 0.98 or newer, as the sign-in this database was opened with names it: dates are written in 0.98's form
    /// (`BaseValue.date`).
    var hasDocmost098Features: Bool { owner?.hasDocmost098Features ?? false }

    /// The newest typed input saved for each field (`TypedInput.key`): an older one that ends later leaves its text alone.
    @ObservationIgnored private var newestInputs: [String: UUID] = [:]

    /// A field's typed text in a save (`setCell`'s `typed`).
    private struct TypedInput {
        let id = UUID()
        let rowId: String
        let propertyId: String
        let text: String

        var key: String { "\(rowId)/\(propertyId)" }
    }

    init(pageId: String, session: AppSession) {
        self.pageId = pageId
        self.session = session
        self.owner = session.ready
        self.selectedViewId = UserDefaults.standard.string(forKey: Self.viewKey(pageId))
    }

    private static func viewKey(_ pageId: String) -> String { "base.view.\(pageId)" }

    private static func calendarDayKey(_ viewId: String) -> String { "base.calendar.\(viewId)" }

    var base: Base? { state.value }

    /// Views in Docmost order, without the form views the web hides too (`Base.shownViews`).
    var views: [BaseView] { base?.shownViews ?? [] }

    var selectedView: BaseView? {
        views.first { $0.id == selectedViewId } ?? views.first
    }

    /// Entry order for "previous / next" in the detail, as on the web: the table's rows; on a board every card by
    /// position; on a calendar its month's entries by date.
    var orderedRowIds: [String] {
        switch selectedView?.kind {
        case .kanban: Self.byPosition(columns.flatMap(\.list.rows)).map(\.id)
        case .calendar: calendarEntries.map(\.rowId)
        default: table.rows.map(\.id)
        }
    }

    // MARK: - Calendar

    /// The day the selected calendar shows, whose month it shows: as last chosen, also in an earlier visit (as the web
    /// keeps it, `base-calendar-date:<viewId>`), else today.
    var calendarDay: CalendarDay {
        guard let view = selectedView else { return CalendarDay(containing: .now) }
        return calendarDays[view.id]
            ?? CalendarDay(UserDefaults.standard.string(forKey: Self.calendarDayKey(view.id)))
            ?? CalendarDay(containing: .now)
    }

    /// The month the calendar shows, its weeks starting on the device's first weekday (`ViewerDateContext`).
    var calendarMonth: BaseCalendarMonth {
        BaseCalendarMonth(containing: calendarDay, weekStart: ViewerDateContext().weekStart)
    }

    /// The calendar's date property (nil until the view names one that holds dates).
    var calendarProperty: BaseProperty? {
        guard let base, let view = selectedView, view.kind == .calendar else { return nil }
        return BaseCalendarLayout.dateProperty(base: base, view: view)
    }

    /// The month's entries in the web's order; while another month's rows are shown, those of the days both share.
    var calendarEntries: [BaseCalendarEntry] {
        guard let property = calendarProperty else { return [] }
        return BaseCalendarLayout.entries(of: calendar.rows, property: property, title: base?.primaryProperty, in: calendarMonth)
    }

    /// Whether the rows shown are those of the calendar's month, not yet those of a month moved to.
    var showsCalendarMonth: Bool { calendar.from == calendarMonth.from.value }

    /// Chooses a day of the calendar; one of another month shows that month, which then loads.
    func chooseCalendarDay(_ day: CalendarDay) async {
        guard let view = selectedView, view.kind == .calendar else { return }
        let shown = calendarMonth
        calendarDays[view.id] = day
        UserDefaults.standard.set(day.value, forKey: Self.calendarDayKey(view.id))
        if calendarMonth != shown { await loadRows() }
    }

    // MARK: - Loading

    func load() async {
        guard owner != nil else { return }
        // Opening offline, the page itself says it shows the saved version.
        let isOpening = state.value == nil
        if isOpening { await restoreUnsent() }
        if state.value == nil {
            if let cached = await ownSession?.cache.read(Base.self, key: CacheKey.base(pageId)) {
                state = .loaded(cached)
                await restoreSnapshot()
            } else {
                state = .loading
            }
        }
        do {
            let base = try await send(Endpoints.Bases.info(pageId: pageId))
            state = .loaded(base)
            await ownSession?.cache.write(base, key: CacheKey.base(pageId))
            await loadRows()
        } catch let error as APIError where error.isGone {
            // Deleted for good or access removed: show that instead of the saved copy, and drop the copy and its rows.
            let keys = [CacheKey.base(pageId)] + views.map { CacheKey.baseView(pageId, viewId: $0.id) }
            state = .failed(error)
            for key in keys { await ownSession?.cache.remove(key: key) }
        } catch is CancellationError {
            // Left while it loaded: the next visit loads again; failed, it showed "Something went wrong" until then.
        } catch {
            let isOffline = if case .network = error as? APIError { true } else { false }
            if state.value == nil { state = .failed(error) } else { showRowsError(error, notice: !(isOpening && isOffline)) }
        }
    }

    /// Back online, a database that shows the device's saved copy, or an error, loads by itself, as a page opened offline
    /// does. Not one whose rows came from the server: loaded anew, it starts at its first page.
    func networkReturned() async {
        if !showsServerRows { await load() }
    }

    func select(_ view: BaseView) async {
        guard view.id != selectedView?.id else { return }
        selectedViewId = view.id
        UserDefaults.standard.set(view.id, forKey: Self.viewKey(pageId))
        table = BaseRowList()
        columns = []
        calendar = BaseCalendarList()
        offBoardRows = [:]
        failedMore = []
        await restoreSnapshot()
        await loadRows()
    }

    /// First result page(s) of the selected view.
    func loadRows() async {
        let sent = await sentDrafts()
        guard let base, let view = selectedView else { return }
        isLoadingRows = true
        rowsError = nil
        showsServerRows = false
        runningLoads += 1
        startedLoads += 1
        let load = startedLoads
        // Switched tabs, moved to another month, the view changed in a reload or loaded again meanwhile: the newer load
        // shows the rows and ends the spinner. An older answer arriving after it would bring back rows deleted since.
        defer {
            loadEnded()
            if load == startedLoads { isLoadingRows = false }
        }
        do {
            switch view.kind {
            case .table:
                let page = try await fetch(filter: BaseLayout.filter(of: view), sorts: BaseLayout.sorts(of: view), cursor: nil)
                guard selectedView == view, load == startedLoads else { return }
                replaceRows {
                    table = BaseRowList(rows: page.items.filter { !deletedRowIds.contains($0.id) }, cursor: page.meta.nextCursor,
                                        hasMore: page.meta.hasNextPage)
                }
                failedMore = []
                merge(page.references)
                reapplyOwnChanges(dropping: sent)
            case .kanban:
                guard let groupBy = BaseLayout.groupByProperty(base: base, view: view) else {
                    columns = []
                    return
                }
                var loaded = BaseLayout.kanbanColumns(view: view, groupBy: groupBy)
                let viewFilter = BaseLayout.filter(of: view)
                // Columns load concurrently; results apply in column order. Leaving or switching views cancels them all,
                // as does the first that fails: as separate tasks they ran on.
                let pages = try await withThrowingTaskGroup(of: (Int, BaseRowsPage).self) { group in
                    for (index, column) in loaded.enumerated() {
                        let filter = BaseLayout.columnFilter(viewFilter: viewFilter, groupBy: groupBy.id, column: column)
                        group.addTask {
                            let page = try await self.fetch(filter: filter, sorts: nil, cursor: nil)
                            return (index, page)
                        }
                    }
                    var pages: [Int: BaseRowsPage] = [:]
                    for try await (index, page) in group { pages[index] = page }
                    return pages
                }
                for index in loaded.indices {
                    guard let page = pages[index] else { continue }
                    loaded[index].list = BaseRowList(
                        rows: Self.byPosition(page.items), cursor: page.meta.nextCursor, hasMore: page.meta.hasNextPage
                    )
                    merge(page.references)
                }
                guard selectedView == view, load == startedLoads else { return }
                // Each card once: one moved between two columns' answers came with both.
                var known = deletedRowIds
                for index in loaded.indices { loaded[index].list.rows.removeAll { !known.insert($0.id).inserted } }
                // An option added while the columns loaded keeps its column, with a card set to it meanwhile.
                if let current = groupByProperty {
                    loaded = Self.kanbanColumns(view: view, groupBy: current, keeping: loaded)
                }
                replaceRows { columns = loaded }
                failedMore = []
                reapplyOwnChanges(dropping: sent)
            case .calendar:
                guard let property = BaseCalendarLayout.dateProperty(base: base, view: view) else {
                    calendar = BaseCalendarList()
                    return
                }
                let month = calendarMonth
                let answer = try await send(Endpoints.Bases.calendarRows(
                    pageId: pageId, propertyId: property.id, from: month.from, to: month.to, filter: BaseLayout.filter(of: view),
                    viewer: ViewerDateContext()
                ))
                // Moved to another month meanwhile: its own load shows its rows.
                guard selectedView == view, calendarMonth == month, load == startedLoads else { return }
                replaceRows {
                    calendar = BaseCalendarList(
                        from: month.from.value, rows: answer.items.filter { !deletedRowIds.contains($0.id) }, total: answer.meta.total,
                        truncated: answer.meta.truncated, timeZone: answer.meta.timeZone
                    )
                }
                merge(answer.references)
                reapplyOwnChanges(dropping: sent)
            }
            await storeSnapshot()
            // Its sheet may have got a newer answer while this one was on its way, or the view leaves it out.
            if let openRowId { await refreshRow(openRowId) }
        } catch is CancellationError {
        } catch {
            if selectedView == view, load == startedLoads { showRowsError(error) }
        }
    }

    /// Shows rows loaded anew, and keeps the entry whose sheet is open should they leave it out (past the first page, or
    /// the filter no longer takes it): the sheet said "Entry not found", and what was typed in it was gone.
    private func replaceRows(_ replace: () -> Void) {
        let open = openRowId.flatMap { row(id: $0) }
        replace()
        showsServerRows = true
        if let open, !deletedRowIds.contains(open.id), row(id: open.id) == nil { offBoardRows[open.id] = open }
    }

    /// The entry a sheet shows as the server has it now: the list may be hours old or the device's saved copy, and a text
    /// changed there went back over what others had written since. Changes made meanwhile stay. Silent when it fails; should
    /// the entry be gone, the next save says so.
    func refreshRow(_ id: String) async {
        runningLoads += 1
        defer { loadEnded() }
        let sent = await sentDrafts()
        guard let current = try? await send(Endpoints.Bases.rowInfo(pageId: pageId, rowId: id)),
              row(id: id) != nil, pending.overlay(rowId: id) == nil, savedDuringLoad[id] == nil
        else { return }
        drop(sent) { $0 == id }
        // One the view leaves out doesn't join its board.
        if groupByProperty != nil, !columns.contains(where: { $0.list.rows.contains { $0.id == id } }) {
            offBoardRows[id] = current
        } else {
            place(current)
        }
        await storeSnapshot()
    }

    private func loadEnded() {
        runningLoads -= 1
        guard runningLoads == 0 else { return }
        savedDuringLoad = [:]
        createdDuringLoad = []
    }

    /// Saved rows stay visible (with a toast if `notice`); with none, the view shows the error with "Try Again". A
    /// calendar's rows count only for their own month.
    private func showRowsError(_ error: any Error, notice: Bool = true) {
        // Leaving the screen cancels the load: no error, it reloads on return.
        guard !Task.isCancelled else { return }
        let showsRows = !table.rows.isEmpty || !columns.isEmpty || (showsCalendarMonth && !calendar.rows.isEmpty)
        if !showsRows { rowsError = error } else if notice { toast = error.userMessage }
    }

    /// Whether the table's next page, or a board column's, failed: its end shows "Try Again" instead of the spinner.
    func loadMoreFailed(columnId: String? = nil) -> Bool {
        guard let view = selectedView else { return false }
        return failedMore.contains(Self.listKey(view, columnId: columnId))
    }

    func loadMoreTable() async {
        guard let view = selectedView, table.hasMore, let cursor = table.cursor else { return }
        let filter = BaseLayout.filter(of: view)
        await loadNextPage(of: Self.listKey(view), in: view, from: cursor, filter: filter, sorts: BaseLayout.sorts(of: view)) {
            table.cursor == cursor
        } add: { page in
            let known = Set(table.rows.map(\.id)).union(deletedRowIds)
            table.rows += page.items.filter { !known.contains($0.id) }
            table.cursor = page.meta.nextCursor
            table.hasMore = page.meta.hasNextPage
        }
    }

    func loadMore(columnId: String) async {
        guard let base, let view = selectedView, let groupBy = BaseLayout.groupByProperty(base: base, view: view),
              let column = columns.first(where: { $0.id == columnId }), column.list.hasMore, let cursor = column.list.cursor
        else { return }
        let filter = BaseLayout.columnFilter(viewFilter: BaseLayout.filter(of: view), groupBy: groupBy.id, column: column)
        await loadNextPage(of: Self.listKey(view, columnId: columnId), in: view, from: cursor, filter: filter, sorts: nil) {
            columns.first { $0.id == columnId }?.list.cursor == cursor
        } add: { page in
            guard let index = columns.firstIndex(where: { $0.id == columnId }) else { return }
            // A card the user changed since the page was asked for stays where that put it.
            let changed = pending.pendingRowIds.union(savedDuringLoad.keys).filter { row(id: $0) != nil }
            let known = Set(columns[index].list.rows.map(\.id)).union(deletedRowIds).union(changed)
            let added = page.items.filter { !known.contains($0.id) }
            // One moved here by someone else since the other columns loaded leaves the column it showed in.
            let addedIds = Set(added.map(\.id))
            for other in columns.indices { columns[other].list.rows.removeAll { addedIds.contains($0.id) } }
            columns[index].list.rows = Self.byPosition(columns[index].list.rows + added)
            columns[index].list.cursor = page.meta.nextCursor
            columns[index].list.hasMore = page.meta.hasNextPage
        }
    }

    /// The table, or a column of a board, of a view: the lists of different views page apart.
    private static func listKey(_ view: BaseView, columnId: String? = nil) -> String {
        columnId.map { "\(view.id)/column/\($0)" } ?? "\(view.id)/table"
    }

    /// The page after `cursor` of a list, which `add` adds while the view still shows the list ending there
    /// (`endsAtCursor`): one loaded anew meanwhile asks from its own cursor. A failure leaves "Try Again" at the list's
    /// end; a stale cursor starts the view again, and leaves "Try Again" should that fail too.
    private func loadNextPage(
        of list: String, in view: BaseView, from cursor: String, filter: JSONValue?, sorts: JSONValue?,
        endsAtCursor: () -> Bool, add: (BaseRowsPage) -> Void
    ) async {
        let request = "\(list) \(cursor)"
        guard loadingMore.insert(request).inserted else { return }
        failedMore.remove(list)
        runningLoads += 1
        defer { loadEnded() }
        var isStale = false
        do {
            let page = try await fetch(filter: filter, sorts: sorts, cursor: cursor)
            if selectedView == view, endsAtCursor() {
                add(page)
                merge(page.references)
            }
        } catch let error as APIError where error.isStaleBaseCursor {
            isStale = true
        } catch is CancellationError {
        } catch {
            if selectedView == view, endsAtCursor() {
                failedMore.insert(list)
                toast = error.userMessage
            }
        }
        loadingMore.remove(request)
        // Only once this request is off the list: nothing then holds up the next page of the first page loaded again.
        guard isStale, endsAtCursor() else { return }
        await restartAfterStaleCursor(in: view)
        // The first page failed too (it says so): the list still ends at the stale cursor, and its end has nothing new
        // to ask for. "Try Again" there sends that cursor once more, which starts the view again.
        if selectedView == view, endsAtCursor() { failedMore.insert(list) }
    }

    /// The row the cursor refers to changed or went since its page loaded (Docmost 0.98): the view loads again from its
    /// first page, as on the web, instead of failing with that cursor on every try. Pending and saved changes stay over
    /// the answer (`loadRows`); should it fail too, it says so.
    private func restartAfterStaleCursor(in view: BaseView) async {
        guard selectedView == view else { return }
        AppLog.ui.info("Rows cursor stale: loading the view again")
        await loadRows()
    }

    /// The board's columns for the options its grouping property has now, each with the rows `shown` has for it: one
    /// added since (`addChoice`) gets an empty column, as the web builds the columns from the property every time.
    private static func kanbanColumns(
        view: BaseView, groupBy: BaseProperty, keeping shown: [BaseKanbanColumn]
    ) -> [BaseKanbanColumn] {
        BaseLayout.kanbanColumns(view: view, groupBy: groupBy).map { column in
            var column = column
            if let list = shown.first(where: { $0.id == column.id })?.list { column.list = list }
            return column
        }
    }

    /// Kanban cards sort by position (web parity: plain string comparison of the keys).
    private static func byPosition(_ rows: [BaseRow]) -> [BaseRow] {
        rows.sorted { ($0.position ?? "") < ($1.position ?? "") }
    }

    /// A page of rows; Docmost 0.98 resolves the view's date filters ("today", "this week") in the device's time zone and
    /// week, as the web's in the browser's.
    private func fetch(filter: JSONValue?, sorts: JSONValue?, cursor: String?) async throws -> BaseRowsPage {
        try await send(Endpoints.Bases.rows(pageId: pageId, filter: filter, sorts: sorts, cursor: cursor, viewer: ViewerDateContext()))
    }

    /// One request with the sign-in this database was opened with (`AppSession.send(_:on:)`); each request checks it
    /// again, so a flow's second request doesn't follow a switch either.
    private func send<Response>(_ endpoint: Endpoint<Response>) async throws -> Response {
        guard let owner else { throw CancellationError() }
        return try await session.send(endpoint, on: owner)
    }

    /// The app's session while it is still the one this database was opened with; nil after a switch or sign-out.
    private var ownSession: ReadySession? {
        guard let owner, session.isStillCurrent(owner) else { return nil }
        return session.ready
    }

    private func merge(_ references: BaseReferences?) {
        if let more = references?.users { users.merge(more) { _, new in new } }
        if let more = references?.pages { pages.merge(more) { _, new in new } }
    }

    // MARK: - Editing

    /// Why the database can't be edited.
    enum ReadOnlyReason {
        /// The server's license doesn't unlock databases (writing requires Business).
        case license
        /// No write permission for this page.
        case permission
        /// No connection: a save would fail at once.
        case offline
    }

    var readOnlyReason: ReadOnlyReason? {
        guard ownSession?.entitlements.has("bases") == true else { return .license }
        guard base?.canEdit == true else { return .permission }
        return isOffline ? .offline : nil
    }

    /// The text a failed save of this cell didn't get to the server, if any.
    func unsavedDraft(rowId: String, propertyId: String) -> String? { unsavedDrafts["\(rowId)/\(propertyId)"] }

    var canEdit: Bool { base != nil && readOnlyReason == nil }

    /// Makes a row available to the detail sheet, loading it by id if the view doesn't show it (a linked entry outside
    /// the loaded rows or the view's filter, as the web does). False if it can't be loaded, with a toast why: the link
    /// opened nothing without a word.
    func fetchRowIfNeeded(_ id: String) async -> Bool {
        if row(id: id) != nil { return true }
        do {
            let row = try await send(Endpoints.Bases.rowInfo(pageId: pageId, rowId: id))
            offBoardRows[row.id] = row
            return true
        } catch is CancellationError {
            return false
        } catch {
            toast = error.userMessage
            return false
        }
    }

    /// Current state of a row from the table, board or calendar.
    func row(id: String) -> BaseRow? {
        if let row = table.rows.first(where: { $0.id == id }) { return row }
        for column in columns {
            if let row = column.list.rows.first(where: { $0.id == id }) { return row }
        }
        if let row = calendar.rows.first(where: { $0.id == id }) { return row }
        return offBoardRows[id]
    }

    /// Grouping property of the selected board.
    var groupByProperty: BaseProperty? {
        guard let base, let view = selectedView, view.kind == .kanban else { return nil }
        return BaseLayout.groupByProperty(base: base, view: view)
    }

    /// The calendar's date property where "New Entry" gives the chosen day: a date property that isn't being converted,
    /// in a database the user can edit (the web's `editableDatePropertyId`).
    var calendarEditableProperty: BaseProperty? {
        guard canEdit, let property = calendarProperty, BaseCalendarLayout.isEditable(property) else { return nil }
        return property
    }

    /// Whether "New Entry" can add a row to the selected view: a board needs its grouping, a calendar a date to give.
    var canCreateRow: Bool {
        guard canEdit, let view = selectedView else { return false }
        switch view.kind {
        case .table: return true
        case .kanban: return groupByProperty != nil
        case .calendar: return calendarEditableProperty != nil
        }
    }

    /// Changes a cell optimistically; the response (with recomputed formulas and "Last edited") replaces the row, and a
    /// failure restores the previous state. `nil` clears the cell.
    /// `typed`: the field's text, kept until the server has it (see `unsavedDrafts`).
    func setCell(rowId: String, propertyId: String, to value: JSONValue?, typed draft: String? = nil) async {
        guard let current = row(id: rowId) else { return }
        let key = "\(rowId)/\(propertyId)"
        // A kept input, shown again and closed unchanged, that the device no longer keeps went to the server meanwhile, or
        // was dropped for good. Sent again, it overwrote what others changed since. The row here may still be older than it.
        if let draft, unsavedDrafts[key] == draft, await sentDrafts()[key] == draft {
            await refreshRow(rowId)
            return
        }
        // The newest input replaces one a failed save kept, for the server too.
        let replacesKept = unsavedDrafts.removeValue(forKey: key) != nil
        keptDraftKeys.remove(key)
        let value = value.flatMap { $0.isNull ? nil : $0 }
        guard current.cells[propertyId] != value else {
            if replacesKept { await forgetUnsent(rowId: rowId, propertyId: propertyId) }
            return
        }
        let input = draft.map { TypedInput(rowId: rowId, propertyId: propertyId, text: $0) }
        await write(rowId: rowId, cells: [propertyId: value ?? .null], position: nil, typed: input)
    }

    /// Moves a card into a column, before `anchorId` (after it if `below`) or to the end. Column and order change in
    /// one call (web parity); the position applies to all views.
    func moveCard(_ rowId: String, to columnId: String, beside anchorId: String? = nil, below: Bool = false) async {
        guard anchorId != rowId, let groupBy = groupByProperty, let current = row(id: rowId),
              let column = columns.first(where: { $0.id == columnId })
        else { return }
        let others = column.list.rows.filter { $0.id != rowId }
        let index = anchorId.flatMap { id in others.firstIndex { $0.id == id } }.map { below ? $0 + 1 : $0 } ?? others.endIndex
        // Where the card shows, not by its own option, which may be one without a column yet (`place`).
        let sourceColumnId = columns.first { $0.list.rows.contains { $0.id == rowId } }?.id
        let position: String
        do {
            // `nil`: already in place.
            guard let key = try FractionalIndex.key(placing: sourceColumnId == columnId ? current.position : nil, at: index,
                                                    among: others.map(\.position))
            else { return }
            position = key
        } catch {
            // It went nowhere without a word.
            toast = error.userMessage
            return
        }
        var cells: [String: JSONValue] = [:]
        if sourceColumnId != columnId {
            cells[groupBy.id] = column.isNoValue ? .null : .string(column.id)
        }
        await write(rowId: rowId, cells: cells, position: position)
    }

    /// Creates a row (table: at the end; board: top or bottom of a column; calendar: on the chosen day); `nil` on
    /// failure or if the view changed.
    func createRow(inColumn columnId: String? = nil, atTop: Bool = false) async -> BaseRow? {
        guard canEdit else { return nil }
        let view = selectedView
        var cells: [String: JSONValue] = [:]
        var position: String?
        if let groupBy = groupByProperty {
            guard let column = columns.first(where: { $0.id == columnId }) ?? columns.first else { return nil }
            if !column.isNoValue { cells[groupBy.id] = .string(column.id) }
            let rows = column.list.rows
            position = atTop
                ? (try? FractionalIndex.jitteredKeyBetween(nil, rows.first?.position))
                : (try? FractionalIndex.jitteredKeyBetween(rows.last?.position, nil))
        } else if view?.kind == .calendar {
            guard let property = calendarEditableProperty else { return nil }
            cells[property.id] = BaseCalendarLayout.value(on: calendarDay, kind: BaseCalendarLayout.kind(of: property))
        }
        let pageId = pageId
        do {
            let created = try await enqueue {
                try await self.send(Endpoints.Bases.createRow(pageId: pageId, cells: cells, position: position))
            }
            // Switched tabs meanwhile: the new view shows the row only if its own load found it; no sheet opens there.
            guard selectedView == view else { return nil }
            add(created)
            if runningLoads > 0 { createdDuringLoad.append((view?.id, created)) }
            lastCreatedRowId = created.id
            await storeSnapshot()
            return created
        } catch {
            toast = error.userMessage
            return nil
        }
    }

    /// Deletes a row (permanently, web parity).
    func deleteRow(_ rowId: String) async {
        guard canEdit, let shown = row(id: rowId) else { return }
        rowsBeingDeleted[rowId] = shown
        defer { rowsBeingDeleted[rowId] = nil }
        let view = selectedView
        let tableIndex = table.rows.firstIndex { $0.id == rowId }
        let calendarIndex = calendar.rows.firstIndex { $0.id == rowId }
        table.rows.removeAll { $0.id == rowId }
        for index in columns.indices {
            columns[index].list.rows.removeAll { $0.id == rowId }
        }
        calendar.rows.removeAll { $0.id == rowId }
        offBoardRows[rowId] = nil
        deletedRowIds.insert(rowId)
        let pageId = pageId
        do {
            _ = try await enqueue { try await self.send(Endpoints.Bases.deleteRow(pageId: pageId, rowId: rowId)) }
            await storeSnapshot()
        } catch {
            deletedRowIds.remove(rowId)
            toast = error.userMessage
            let old = rowsBeingDeleted[rowId] ?? shown
            // Switched tabs meanwhile: the new view loaded without the row, so it loads again to show it if it fits.
            guard selectedView == view else {
                await loadRows()
                return
            }
            if let tableIndex, !table.rows.contains(where: { $0.id == rowId }) {
                table.rows.insert(old, at: min(tableIndex, table.rows.count))
            }
            if let calendarIndex, !calendar.rows.contains(where: { $0.id == rowId }) {
                calendar.rows.insert(old, at: min(calendarIndex, calendar.rows.count))
            }
            if groupByProperty != nil { place(old) }
            await storeSnapshot()
        }
    }

    /// Uploads a staged file (`UploadFile`) to the database's page and adds it to the cell; the staged copy goes
    /// afterwards. Returns whether the cell has it.
    @discardableResult
    func attachFile(rowId: String, propertyId: String, file: UploadFile) async -> Bool {
        defer { file.remove() }
        guard canEdit, let owner else { return false }
        isUploading = true
        defer { isUploading = false }
        let pageId = pageId
        let mimeType = file.mimeType
        do {
            let attachment = try await session.perform(on: owner) {
                try await $0.uploadAttachment(pageId: pageId, fileName: file.fileName, mimeType: file.mimeType, fileURL: file.fileURL)
            }
            let added = BaseValue.file(attachment, mimeType: mimeType)
            return await changeList(rowId: rowId, propertyId: propertyId) { $0 + [added] }
        } catch {
            toast = error.userMessage
            return false
        }
    }

    /// Takes a file out of the cell.
    func removeFile(_ fileId: String, rowId: String, propertyId: String) async {
        await changeList(rowId: rowId, propertyId: propertyId) { $0.filter { $0["id"]?.stringValue != fileId } }
    }

    /// Ticks an option or a person in a cell that holds several, or unticks it.
    func setListed(_ id: String, _ isListed: Bool, rowId: String, propertyId: String) async {
        await changeList(rowId: rowId, propertyId: propertyId) { ids in
            guard isListed else { return ids.filter { $0 != .string(id) } }
            return ids.contains(.string(id)) ? ids : ids + [.string(id)]
        }
    }

    /// Changes a cell's list (files, options, people) as the server has it, not as the screen loaded it (there are no live
    /// updates): the server replaces the whole cell, so what someone else, or an upload before this one, added meanwhile
    /// would go. A row the view no longer holds loads first. Returns whether the server took it.
    @discardableResult
    private func changeList(rowId: String, propertyId: String, _ change: @escaping @MainActor @Sendable ([JSONValue]) -> [JSONValue]) async -> Bool {
        // Deleted while the file uploaded: it has no place to go.
        guard !deletedRowIds.contains(rowId), await fetchRowIfNeeded(rowId), let shown = row(id: rowId) else { return false }
        let cells: @MainActor @Sendable (BaseRow) -> [String: JSONValue] = { row in
            let current = row.cells[propertyId]
            // One person by itself: from before the property took several.
            let list = change(current?.arrayValue ?? current?.stringValue.map { [.string($0)] } ?? [])
            return [propertyId: list.isEmpty ? .null : .array(list)]
        }
        return await write(rowId: rowId, cells: cells(shown), position: nil, onServersRow: cells)
    }

    /// Changes a cell's date as the server has it, for the reason in `changeList`: a new start wrote back the end the
    /// screen had loaded, and one a collaborator had set since was gone. `change`: nil where nothing changes.
    func changeDate(rowId: String, propertyId: String, _ change: @escaping @MainActor @Sendable (BaseDateCell?) -> JSONValue?) async {
        guard let shown = row(id: rowId) else { return }
        let cells: @MainActor @Sendable (BaseRow) -> [String: JSONValue] = { row in
            let current = row.cells[propertyId]
            return [propertyId: change(BaseDateCell(current)) ?? current ?? .null]
        }
        let now = cells(shown)
        guard now[propertyId] != shown.cells[propertyId] ?? .null else { return }
        await write(rowId: rowId, cells: now, position: nil, onServersRow: cells)
    }

    /// Adds a select or multi-select option (not status, web parity); waits for the server before a cell gets it.
    func addChoice(named name: String, to propertyId: String) async -> BaseChoice? {
        guard canEdit, var base, let property = base.property(id: propertyId),
              property.kind == .select || property.kind == .multiSelect
        else { return nil }
        let existing = BaseLayout.choices(of: property)
        let choice = BaseChoice(
            id: BaseValue.newChoiceId(), name: name,
            color: BaseValue.choiceColors[existing.count % BaseValue.choiceColors.count]
        )
        let pageId = pageId
        do {
            let result = try await enqueue {
                // Onto the server's current options, not the copy loaded with the screen (there are no live updates): the
                // server replaces the whole list, so options others added, renamed or recolored meanwhile would go.
                let current = try await self.send(Endpoints.Bases.info(pageId: pageId)).property(id: propertyId)
                let options = BaseValue.typeOptions((current ?? property).typeOptions, adding: choice)
                return try await self.send(Endpoints.Bases.updateProperty(pageId: pageId, propertyId: propertyId, typeOptions: options))
            }
            // A reload may have brought a newer base meanwhile.
            base = self.base ?? base
            base.replace(result.property)
            state = .loaded(base)
            // An option of the board's grouping property gets its column now, so the card the picker sets to it stays
            // on the board. A board still loading, or showing its error, gets its columns from its load.
            if let view = selectedView, let groupBy = groupByProperty, groupBy.id == propertyId, !columns.isEmpty {
                columns = Self.kanbanColumns(view: view, groupBy: groupBy, keeping: columns)
            }
            await ownSession?.cache.write(base, key: CacheKey.base(pageId))
            return choice
        } catch {
            toast = error.userMessage
            return nil
        }
    }

    /// People search (web parity): all workspace members; without a query, the first ten. Throws when the search fails,
    /// which the picker showed as "No people found".
    func suggestPeople(_ query: String) async throws -> [SearchSuggestions.UserSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = Endpoints.Search.suggest(query: trimmed, users: true, pages: false, limit: trimmed.isEmpty ? 10 : 25)
        return try await send(endpoint).users ?? []
    }

    /// Page search (web parity): pages in the database's space first. Throws as `suggestPeople` does.
    func suggestPages(_ query: String) async throws -> [SearchSuggestions.PageSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = Endpoints.Search.suggest(
            query: trimmed, users: false, pages: true, spaceId: base?.spaceId, limit: trimmed.isEmpty ? 5 : 25
        )
        return try await send(endpoint).pages ?? []
    }

    /// Records picked people and pages so cells show their names right away.
    func remember(user: UserRef) { users[user.id] = user }
    func remember(page: PageRef) { pages[page.id] = page }

    // MARK: Internal writes

    /// Cell patch and/or new position of a row: queued and shown immediately.
    /// `typed`: a field's text, kept on the device before it is sent (`UnsentCell`), like a page's title, so it survives
    /// the app ending meanwhile; after a failed save its field shows it again (`unsavedDrafts`). `onServersRow`: works out
    /// the cells to send from the row as the server has it, read in the queue right before the write; `cells` show until
    /// the answer. Returns whether the server took it.
    @discardableResult
    private func write(rowId: String, cells: [String: JSONValue], position: String?, typed input: TypedInput? = nil,
                       onServersRow: (@MainActor @Sendable (BaseRow) -> [String: JSONValue])? = nil) async -> Bool {
        // Not `canEdit`: a field that saves as the database turns read-only offline still tries, so its text is kept.
        guard let current = row(id: rowId) else { return false }
        // At once, not after the writes before this one, whose requests may take until their timeout: an older input for
        // the field can't come back over this one.
        let keeping = input.map { input in
            newestInputs[input.key] = input.id
            session.unsentEdits.cellsBeingSaved.insert(input.id)
            return Task { await keepUnsent(input, value: cells[input.propertyId] ?? .null) }
        }
        defer { if let input { session.unsentEdits.cellsBeingSaved.remove(input.id) } }
        guard base?.canEdit == true, ownSession?.entitlements.has("bases") == true else {
            // Its session ended (401) or lost the right to edit while the field was typed in: the text waits, as a title's.
            if let input {
                unsavedDrafts[input.key] = input.text
                if await keeping?.value == true { showKept(input) }
            }
            return false
        }
        var isSaved = false
        let view = selectedView
        let change = pending.begin(current, cells: cells, position: position)
        place(pending.overlay(rowId: rowId))
        let pageId = pageId
        do {
            let saved = try await enqueue {
                _ = await keeping?.value
                var sent = cells
                if let onServersRow { sent = onServersRow(try await self.send(Endpoints.Bases.rowInfo(pageId: pageId, rowId: rowId))) }
                return try await self.send(Endpoints.Bases.updateRow(pageId: pageId, rowId: rowId, cells: sent, position: position))
            }
            isSaved = true
            pending.confirm(change, saved: saved)
            if rowsBeingDeleted[rowId] != nil { rowsBeingDeleted[rowId] = pending.overlay(rowId: rowId) }
            if runningLoads > 0 { savedDuringLoad[rowId] = saved }
            if let input { await forgetUnsent(input, kept: await keeping?.value == true) }
        } catch {
            pending.drop(change)
            if rowsBeingDeleted[rowId] != nil { rowsBeingDeleted[rowId] = pending.overlay(rowId: rowId) }
            toast = failureMessage(error, cells: cells)
            if let input {
                // At once: the row shows its old value again as soon as any change of it ends.
                if newestInputs[input.key] == input.id { unsavedDrafts[input.key] = input.text }
                let kept = await keeping?.value == true
                if UnsentChanges.isFinal(error) {
                    // It can never go (entry deleted, value refused).
                    await forgetUnsent(input, kept: kept)
                } else if kept {
                    showKept(input)
                }
            }
        }
        // Switched tabs meanwhile: update the row only where the new view shows it, never add it there.
        if let display = pending.overlay(rowId: rowId), selectedView == view || row(id: rowId) != nil { place(display) }
        if pending.settle(rowId) { await storeSnapshot() }
        return isSaved
    }

    /// The user's new rows, saved and pending changes over a rows answer the server may have given before them; changes
    /// only for rows the answer shows, and new rows only in the view they were made in, so a view switched to meanwhile
    /// gets no row it leaves out. `sent`: the texts that make way for the answer (`sentDrafts`).
    private func reapplyOwnChanges(dropping sent: [String: String]) {
        func shown(_ id: String) -> Bool {
            table.rows.contains { $0.id == id } || columns.contains { $0.list.rows.contains { $0.id == id } }
                || calendar.rows.contains { $0.id == id }
        }
        for (viewId, row) in createdDuringLoad where viewId == selectedView?.id && !shown(row.id) && !deletedRowIds.contains(row.id) {
            add(row)
        }
        for row in savedDuringLoad.values where shown(row.id) { place(row) }
        for rowId in pending.pendingRowIds where shown(rowId) { place(pending.overlay(rowId: rowId)) }
        // A row being saved shows as it was before the answer.
        drop(sent) { shown($0) && !pending.pendingRowIds.contains($0) }
    }

    /// Failed-save message; on "Cell validation failed" it says which value is invalid, not the server's English text.
    private func failureMessage(_ error: Error, cells: [String: JSONValue]) -> String {
        guard case .validation(let messages, _)? = error as? APIError, messages.contains("Cell validation failed"),
              cells.count == 1, let property = base?.properties.first(where: { $0.id == cells.keys.first })
        else { return error.userMessage }
        switch property.kind {
        case .url: return String(localized: "Not a valid link")
        case .email: return String(localized: "Not a valid email address")
        default: return String(localized: "Invalid value for “\(property.name)”")
        }
    }

    /// A new row in the selected view: on the board in its column, at the end of the table or the calendar's rows.
    private func add(_ row: BaseRow) {
        if groupByProperty != nil {
            place(row)
        } else if selectedView?.kind == .calendar {
            calendar.rows.append(row)
        } else {
            table.rows.append(row)
        }
    }

    /// Applies a row to table, board and calendar: in the table it keeps its place, on the calendar it shows by its new
    /// date; on the board it moves to its grouping value's column, ordered by position, or into `offBoardRows` if that
    /// column isn't shown.
    private func place(_ row: BaseRow?) {
        guard let row, !deletedRowIds.contains(row.id) else { return }
        if let index = table.rows.firstIndex(where: { $0.id == row.id }) {
            table.rows[index] = row
        }
        if let index = calendar.rows.firstIndex(where: { $0.id == row.id }) {
            calendar.rows[index] = row
        }
        if offBoardRows[row.id] != nil { offBoardRows[row.id] = row }
        guard let groupBy = groupByProperty else { return }
        var target = BaseLayout.columnId(of: row, groupBy: groupBy)
        // An option others added since the board loaded has no column yet: the card keeps the one it shows in, also after
        // a move or a delete that failed.
        if target != BaseKanbanColumn.noValueId, !BaseLayout.choices(of: groupBy).contains(where: { $0.id == target }) {
            let key = "\(row.id)/\(target)"
            let shown = keptColumns[key] ?? columns.first { $0.list.rows.contains { $0.id == row.id } }?.id
            keptColumns[key] = shown
            target = shown ?? target
        }
        for index in columns.indices {
            columns[index].list.rows.removeAll { $0.id == row.id }
        }
        guard let index = columns.firstIndex(where: { $0.id == target }) else {
            offBoardRows[row.id] = row
            return
        }
        offBoardRows[row.id] = nil
        let key = row.position ?? ""
        let rows = columns[index].list.rows
        let insertAt = rows.firstIndex { ($0.position ?? "") > key } ?? rows.endIndex
        columns[index].list.rows.insert(row, at: insertAt)
    }

    /// Appends an operation to the write queue and waits for its result. A write that waited past a switch or sign-out
    /// doesn't go out: each request checks the session the database was opened with (`send`).
    private func enqueue<Output: Sendable>(
        _ operation: @escaping @MainActor @Sendable () async throws -> Output
    ) async throws -> Output {
        let previous = writeQueue
        let task = Task { @MainActor in
            await previous?.value
            return try await operation()
        }
        writeQueue = Task { _ = try? await task.value }
        return try await task.value
    }

    // MARK: - Kept for the server

    /// Holds a field's text on the device as the app leaves the front while it is typed in (`HeldInput`). Not one unchanged
    /// since it was saved or kept, nor half an address, which would take the place of a whole one that waits.
    func holdInput(rowId: String, propertyId: String, value: JSONValue?, typed: String) -> Task<Void, Never>? {
        let key = "\(rowId)/\(propertyId)", kept = unsavedDrafts[key]
        guard let store = owner?.unsentChanges, let current = row(id: rowId), typed != kept,
              BaseValue.isComplete(typed, for: base?.property(id: propertyId)?.kind),
              current.cells[propertyId] ?? .null != value ?? .null || kept != nil else { return nil }
        let cell = UnsentCell(basePageId: pageId, rowId: rowId, propertyId: propertyId, value: value ?? .null, typed: typed,
                              propertyName: base?.property(id: propertyId)?.name ?? "", id: UUID())
        heldInputs[key] = cell.id
        return session.unsentEdits.hold(in: store) { $0.cells[cell.key] = cell }
    }

    /// The app is back, or the text waits for the server (`keepUnsent`), or it needs no save. With `id`, only while it is
    /// still that one (`heldInput`): a slow save's end would drop what was typed since.
    @discardableResult
    func dropHeldInput(rowId: String, propertyId: String, id: UUID? = nil) -> Task<Void, Never>? {
        let field = "\(rowId)/\(propertyId)"
        guard let held = heldInputs[field], id == nil || id == held, let store = owner?.unsentChanges else { return nil }
        heldInputs[field] = nil
        let key = UnsentCell.key(basePageId: pageId, rowId: rowId, propertyId: propertyId)
        return session.unsentEdits.hold(in: store) { $0.cells[key] = nil }
    }

    func heldInput(rowId: String, propertyId: String) -> UUID? { heldInputs["\(rowId)/\(propertyId)"] }

    /// The field shows a failed save's text (`unsavedDrafts`), which waits on the device: it goes once the server can be
    /// reached. Not if a newer input replaced it.
    private func showKept(_ input: TypedInput) {
        guard newestInputs[input.key] == input.id else { return }
        keptDraftKeys.insert(input.key)
        toast = String(localized: "The change goes to the server once it can be reached.")
    }

    /// Keeps a field's input for the server (`UnsentCell`; `AppSession.sendUnsentCells` sends it); false if it can't be
    /// kept. In the store of the sign-in the database was opened with, also after a switch: it goes once that is back.
    private func keepUnsent(_ input: TypedInput, value: JSONValue) async -> Bool {
        guard let store = owner?.unsentChanges else { return false }
        let held = heldInput(rowId: input.rowId, propertyId: input.propertyId)
        let cell = UnsentCell(basePageId: pageId, rowId: input.rowId, propertyId: input.propertyId, value: value, typed: input.text,
                              propertyName: base?.property(id: input.propertyId)?.name ?? "", id: input.id)
        await UnsentEdits.takeOverHeld(in: store)
        do {
            try await store.update([String: UnsentCell].self, key: CacheKey.unsentCells, initial: [:]) { $0[cell.key] = cell }
            // Before it is sent: held on, the app's next run could send it once more, over what others changed since.
            if let held { await dropHeldInput(rowId: input.rowId, propertyId: input.propertyId, id: held)?.value }
            return true
        } catch {
            AppLog.ui.error("Field not kept: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Drops the input, or, where it couldn't be kept, the older one it replaces; one newer than it stays.
    private func forgetUnsent(_ input: TypedInput, kept: Bool) async {
        guard kept || newestInputs[input.key] == input.id else { return }
        await forgetUnsent(rowId: input.rowId, propertyId: input.propertyId, id: kept ? input.id : nil)
    }

    /// What the device keeps for the field; with `id`, only while it is still that input.
    private func forgetUnsent(rowId: String, propertyId: String, id: UUID? = nil) async {
        let key = UnsentCell.key(basePageId: pageId, rowId: rowId, propertyId: propertyId)
        try? await owner?.unsentChanges.update([String: UnsentCell].self, key: CacheKey.unsentCells, initial: [:]) { cells in
            if id == nil || cells[key]?.id == id { cells[key] = nil }
        }
    }

    /// The inputs kept for this database's fields (`keepUnsent`), as it opens: their fields show them until they reach the
    /// server. Not at a later load: it brought back one that a newer input was replacing while its save was out.
    private func restoreUnsent() async {
        guard let cells = await keptCells() else { return }
        for cell in cells.values where cell.basePageId == pageId {
            unsavedDrafts["\(cell.rowId)/\(cell.propertyId)"] = cell.typed
            keptDraftKeys.insert("\(cell.rowId)/\(cell.propertyId)")
        }
    }

    /// The kept texts that have gone to the server, or were dropped for good: a row asked for from here on has them, or what
    /// others made of them since, and they make way for it (`drop`). Gone without it, their fields fell back to the older
    /// row's value. None when what the device keeps can't be read, so that an input isn't lost for it.
    private func sentDrafts() async -> [String: String] {
        let shown = unsavedDrafts.filter { keptDraftKeys.contains($0.key) }
        guard !shown.isEmpty, let cells = await keptCells() else { return [:] }
        return shown.filter { cells["\(pageId)/\($0.key)"]?.typed != $0.value }
    }

    /// Stops showing the texts of `sentDrafts` whose row has come in since.
    private func drop(_ sent: [String: String], where hasComeIn: (String) -> Bool) {
        for (key, draft) in sent where unsavedDrafts[key] == draft && hasComeIn(String(key.prefix { $0 != "/" })) {
            unsavedDrafts[key] = nil
            keptDraftKeys.remove(key)
        }
    }

    /// The fields the device keeps for the server, of every database; nil when they can't be read.
    private func keptCells() async -> [String: UnsentCell]? {
        guard let store = owner?.unsentChanges else { return nil }
        await UnsentEdits.takeOverHeld(in: store)
        do {
            return try await store.read([String: UnsentCell].self, key: CacheKey.unsentCells) ?? [:]
        } catch {
            AppLog.ui.error("Kept fields unreadable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - Cache

    private func snapshotKey() -> String? {
        selectedView.map { CacheKey.baseView(pageId, viewId: $0.id) }
    }

    private func storeSnapshot() async {
        guard let cache = ownSession?.cache, let key = snapshotKey(), let view = selectedView else { return }
        let snapshot = BaseViewSnapshot(
            table: view.kind == .table ? table : nil, columns: view.kind == .kanban ? columns : nil,
            calendar: view.kind == .calendar ? calendar : nil, users: users, pages: pages
        )
        await cache.write(snapshot, key: key)
    }

    private func restoreSnapshot() async {
        guard let cache = ownSession?.cache, let key = snapshotKey(),
              let snapshot = await cache.read(BaseViewSnapshot.self, key: key), key == snapshotKey()
        else { return }
        // A calendar's copy from before the app showed calendars holds its rows as a table, which the calendar doesn't
        // show.
        if let cached = snapshot.table, selectedView?.kind != .calendar { table = cached }
        if let cached = snapshot.columns { columns = cached }
        if let cached = snapshot.calendar { calendar = cached }
        table.rows.removeAll { deletedRowIds.contains($0.id) }
        for index in columns.indices { columns[index].list.rows.removeAll { deletedRowIds.contains($0.id) } }
        calendar.rows.removeAll { deletedRowIds.contains($0.id) }
        users.merge(snapshot.users) { current, _ in current }
        pages.merge(snapshot.pages) { current, _ in current }
    }
}
