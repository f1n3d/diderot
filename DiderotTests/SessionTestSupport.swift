import Foundation
import Synchronization
import Testing
import DocmostKit
@testable import Diderot

/// What the session race tests share (`AppSessionRaceTests`): two servers, a store of sign-ins per test, and sessions
/// signed in to them that `StubURLProtocol` answers.
protocol SessionStubbing {
    /// The test's sign-ins.
    var store: SessionStore { get }
}

extension SessionStubbing {
    var a: URL { URL(string: "https://a.example.com")! }
    var b: URL { URL(string: "https://b.example.com")! }

    func keptCells(_ session: AppSession) async throws -> [UnsentCell] {
        let store = try #require(session.ready?.unsentChanges)
        return Array((try await store.read([String: UnsentCell].self, key: CacheKey.unsentCells) ?? [:]).values)
    }

    /// A database on a with a Business license, editable, its table showing row r1 (no cells). `type`: its property p1's.
    func editableBase(type: String = "text") async throws -> (BaseModel, AppSession) {
        _ = try await sessionOnA()
        let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
        await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
        let session = AppSession(sessionStore: store, environment: SessionEnvironment.stubbed())
        await session.restore()
        let pageId = "base-\(UUID().uuidString)"
        UserDefaults.standard.removeObject(forKey: "base.view.\(pageId)")
        let model = BaseModel(pageId: pageId, session: session)
        StubURLProtocol.body.withLock {
            $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "p1", "name": "Text", "type": "\#(type)"}, {"id": "p2", "name": "Notiz", "type": "text"}], "views": [{"id": "v1", "name": "A", "type": "table", "position": "a"}]}}"#
        }
        await model.load()
        StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
        await model.loadRows()
        StubURLProtocol.body.withLock { $0 = nil }
        return (model, session)
    }

    static func rows(_ id: String) -> String {
        #"{"data": {"items": [{"id": "\#(id)", "cells": {}}], "meta": {"hasNextPage": false}}}"#
    }

    /// A page of the row `id`, placed by its id, and with `next` more behind that cursor.
    static func rows(_ id: String, next: String?) -> String {
        let meta = next.map { #"{"hasNextPage": true, "nextCursor": "\#($0)"}"# } ?? #"{"hasNextPage": false}"#
        return #"{"data": {"items": [{"id": "\#(id)", "cells": {}, "position": "\#(id)"}], "meta": \#(meta)}}"#
    }

    static func results(_ id: String) -> String {
        #"{"data": {"items": [{"id": "\#(id)"}]}}"#
    }

    /// A page of search results with these ids, in this order.
    static func results(_ ids: [String]) -> String {
        let items = ids.map { #"{"id": "\#($0)"}"# }.joined(separator: ", ")
        return #"{"data": {"items": [\#(items)]}}"#
    }

    /// Signed in to a, with b saved as well.
    func sessionOnA() async throws -> AppSession {
        try store.save(StoredSession(serverURL: b, token: "b"))
        try store.save(StoredSession(serverURL: a, token: "a"))
        let session = AppSession(sessionStore: store, environment: SessionEnvironment.stubbed())
        await session.restore()
        try #require(session.ready?.server.url == a)
        return session
    }

    /// Signed in to a with a Business license; an editable database with two boards by "s" (no choices, so only the
    /// "No value" column), the first one showing r1.
    func boardsOnA() async throws -> (AppSession, BaseModel) {
        let business = try JSONDecoder().decode(Entitlements.self, from: Data(#"{"tier": "business", "features": ["bases"]}"#.utf8))
        await DiskCache(scope: a.absoluteString).write(business, key: CacheKey.entitlements)
        let session = try await sessionOnA()
        let model = BaseModel(pageId: "base-\(UUID().uuidString)", session: session)
        // The rows request gets the base as its answer too, so the rows load again below.
        StubURLProtocol.body.withLock {
            $0 = #"{"data": {"id": "b", "permissions": {"canEdit": true}, "properties": [{"id": "s", "name": "S", "type": "select"}], "views": [{"id": "v1", "name": "A", "type": "kanban", "position": "a", "config": {"groupByPropertyId": "s"}}, {"id": "v2", "name": "B", "type": "kanban", "position": "b", "config": {"groupByPropertyId": "s"}}]}}"#
        }
        await model.load()
        StubURLProtocol.body.withLock { $0 = Self.rows("r1") }
        await model.loadRows()
        try #require(model.columns.map { $0.list.rows.map(\.id) } == [["r1"]])
        return (session, model)
    }

    /// A start with a's sign-in saved, a out of reach and nothing of a saved to show: the sign-in screen, unchecked.
    /// `change`: to the session's environment.
    func uncheckedStartOnA(_ change: (inout SessionEnvironment) -> Void = { _ in }) async throws -> AppSession {
        try store.save(StoredSession(serverURL: a, token: "a"))
        await removeCaches()
        StubURLProtocol.offline.withLock { $0 = true }
        var environment = SessionEnvironment.stubbed()
        change(&environment)
        let session = AppSession(sessionStore: store, environment: environment)
        await session.restore()
        StubURLProtocol.offline.withLock { $0 = false }
        let signedOut = if case .signedOut(let server) = session.state { server.url == a } else { false }
        try #require(signedOut && session.uncheckedSignIn?.token == "a")
        return session
    }

    /// Signed in to a from the offline cache (a start without network), with b saved as well. `change`: to the session's
    /// environment.
    func offlineSessionOnA(_ change: (inout SessionEnvironment) -> Void = { _ in }) async throws -> AppSession {
        _ = try await sessionOnA()
        StubURLProtocol.offline.withLock { $0 = true }
        var environment = SessionEnvironment.stubbed()
        change(&environment)
        let session = AppSession(sessionStore: store, environment: environment)
        await session.restore()
        StubURLProtocol.offline.withLock { $0 = false }
        try #require(session.ready?.restoredOffline == true)
        return session
    }

    /// Another user, u2, signs in to `server` through the in-app browser; afterwards the stub answers with u1 again.
    static func signInAnotherUser(to session: AppSession, at server: URL) async {
        let payload = Data(#"{"type":"access","exp":4102444800}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        StubURLProtocol.body.withLock {
            $0 = #"{"data": {"user": {"id": "u2", "email": "u2@example.com"}, "workspace": {"id": "w1", "name": "Docs"}}}"#
        }
        defer { StubURLProtocol.body.withLock { $0 = nil } }
        do {
            try await session.signIn(withToken: "e30.\(payload).sig", at: ServerInfo(url: server, workspace: nil))
        } catch {
            Issue.record("u2 didn't sign in: \(error)")
        }
    }

    /// The user the server's offline cache holds.
    func cachedUserId(_ server: URL) async -> String? {
        await DiskCache(scope: server.absoluteString).read(CurrentUser.self, key: CacheKey.currentUser)?.user.id
    }

    func removeCaches() async {
        for url in [a, b] { await DiskCache(scope: url.absoluteString).removeAll() }
    }
}


extension SessionEnvironment {
    /// The app's, answered by `protocolClasses`, without the device around it: the network is there and stays as it
    /// is (on a Mac without network, or at a Wi-Fi change, the real monitor started the session's retries in the
    /// middle of a test), and a server's data goes without the URL cache and WebKit's stores, which took seconds on
    /// GitHub's runners. A test about either sets its own.
    static func stubbed(_ protocolClasses: [AnyClass] = [StubURLProtocol.self]) -> SessionEnvironment {
        var environment = SessionEnvironment(protocolClasses: protocolClasses)
        environment.hasNoNetwork = { false }
        environment.networkReturns = {
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            return false
        }
        environment.removeLocalData = { url, removal in TempFile.removeAll(server: url, uploads: removal.uploads) }
        return environment
    }
}

/// Before and after each test it applies to, `StubURLProtocol` answers as at the start and a's and b's offline caches
/// are empty: a test that ended early (a failed `#require`, its time limit) left its hooks and copies to the tests
/// after it, and they failed for them.
nonisolated struct FreshStub: TestTrait, SuiteTrait, TestScoping {
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @concurrent @Sendable () async throws -> Void) async throws {
        // A suite has nothing of its own to reset.
        guard testCase != nil else { return try await function() }
        await Self.reset()
        do { try await function() } catch { await Self.reset(); throw error }
        await Self.reset()
    }

    private static func reset() async {
        StubURLProtocol.reset()
        for server in ["https://a.example.com", "https://b.example.com"] { await DiskCache(scope: server).removeAll() }
    }
}

extension Trait where Self == FreshStub {
    static var freshStub: Self { Self() }
}

/// `SecretStore` in memory instead of the keychain.
nonisolated final class MemorySecretStore: SecretStore {
    private let storage = Mutex<[String: Data]>([:])
    /// When each item was last saved; tests may set it.
    let modified = Mutex<[String: Date]>([:])

    func save(_ data: Data, account: String) throws {
        storage.withLock { $0[account] = data }
        modified.withLock { $0[account] = .now }
    }

    func load(account: String) throws -> Data? {
        storage.withLock { $0[account] }
    }

    func delete(account: String) throws {
        storage.withLock { _ = $0.removeValue(forKey: account) }
        modified.withLock { _ = $0.removeValue(forKey: account) }
    }

    func modificationDate(account: String) throws -> Date? {
        modified.withLock { $0[account] }
    }
}

/// Answers every request with the same user (or `body`, with `status`) or fails while `offline`; endpoints expecting
/// something else fall back as on errors. `beforeNextAnswer` runs once while the next request waits (slow network).
nonisolated final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    static let beforeNextAnswer = Mutex<(@Sendable () async -> Void)?>(nil)
    /// Host and path (`a.example.com/api/users/me`) of the request that takes `beforeNextAnswer`; `nil`: the next one.
    /// Taken by any other request (another session's, a background check), the hook delays nothing the test awaits.
    static let beforeNextAnswerFor = Mutex<String?>(nil)
    static let offline = Mutex(false)
    /// While set, every request fails with this error, as while `offline`: `.timedOut` for a server that can't be
    /// reached, the same `afterSending()` for one that got the request and answers later than the request waits.
    static let failure = Mutex<URLError?>(nil)
    /// How many of the next requests get no answer, as from a server behind a VPN that is off (they wait until cancelled).
    static let unanswered = Mutex(0)
    static let body = Mutex<String?>(nil)
    static let status = Mutex(200)
    /// Host and path of every request, for tests that check where requests went (they empty it first).
    static let requests = Mutex<[String]>([])
    /// The last request body by host and path, for tests that check what went out.
    static let bodies = Mutex<[String: Data]>([:])

    /// As at the start: no hook, the user as the answer, nothing recorded.
    static func reset() {
        beforeNextAnswer.withLock { $0 = nil }
        beforeNextAnswerFor.withLock { $0 = nil }
        offline.withLock { $0 = false }
        failure.withLock { $0 = nil }
        unanswered.withLock { $0 = 0 }
        body.withLock { $0 = nil }
        status.withLock { $0 = 200 }
        requests.withLock { $0 = [] }
        bodies.withLock { $0 = [:] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append((request.url?.host ?? "") + (request.url?.path ?? "")) }
        if let body = Self.body(of: request) {
            Self.bodies.withLock { $0[(request.url?.host ?? "") + (request.url?.path ?? "")] = body }
        }
        if Self.offline.withLock({ $0 }) {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if let failure = Self.failure.withLock({ $0 }) {
            client?.urlProtocol(self, didFailWithError: failure)
            return
        }
        if Self.unanswered.withLock({ count in
            guard count > 0 else { return false }
            count -= 1
            return true
        }) { return }
        let target = (request.url?.host ?? "") + (request.url?.path ?? "")
        let isFor = Self.beforeNextAnswerFor.withLock { $0 }.map { $0 == target } ?? true
        let action = isFor ? Self.beforeNextAnswer.withLock { $0.take() } : nil
        // The task gets the stub unchecked. The class is `@unchecked Sendable`, yet once the tests of #196 and #197 were in
        // the target, Xcode 27.1 took `self` here for non-Sendable on every build ("passing closure as a 'sending'
        // parameter risks causing data races … closure captures 'self'"), while each branch alone built.
        nonisolated(unsafe) let stub = self
        Task {
            await action?()
            let body = StubURLProtocol.body.withLock { $0 } ?? #"{"data": {"user": {"id": "u1", "email": "u1@example.com"}, "workspace": {"id": "w1", "name": "Docs"}}}"#
            let status = StubURLProtocol.status.withLock { $0 }
            stub.client?.urlProtocol(stub, didReceive: HTTPURLResponse(url: stub.request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            stub.client?.urlProtocol(stub, didLoad: Data(body.utf8))
            stub.client?.urlProtocolDidFinishLoading(stub)
        }
    }

    override func stopLoading() {}

    /// A request's body, which URLSession hands over as a stream.
    private static func body(of request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
