import Foundation
import Synchronization
import Testing
@testable import DocmostKit

/// Multiple stored sign-ins: one entry per server, selection, removal, migration of the legacy single entry.
struct SessionStoreTests {
    private let wiki = URL(string: "https://wiki.example.com")!
    private let docs = URL(string: "https://docs.example.org")!

    private func session(_ url: URL, token: String = "t", workspace: String? = nil) -> StoredSession {
        StoredSession(serverURL: url, token: token, email: "me@example.com", workspaceName: workspace)
    }

    @Test func upsertReplacesSameServerAndSelectsIt() {
        var accounts = StoredAccounts()
        accounts.upsert(session(wiki, token: "old"))
        accounts.upsert(session(docs))
        #expect(accounts.sessions.count == 2)
        #expect(accounts.current?.serverURL == docs)
        accounts.upsert(session(URL(string: "https://WIKI.example.com/")!, token: "new"))
        #expect(accounts.sessions.count == 2)
        #expect(accounts.current?.token == "new")
        // The URL the server was added with stays: what the app keeps for it is named by that one.
        #expect(accounts.sessions.map(\.serverURL) == [wiki, docs] && accounts.current?.serverURL == wiki)
        // Any spelling finds and removes it.
        #expect(accounts.session(for: URL(string: "https://wiki.example.com:443/")!)?.token == "new")
        accounts.remove(serverURL: URL(string: "HTTPS://Wiki.example.com")!)
        #expect(accounts.sessions.map(\.serverURL) == [docs] && accounts.current == nil)
    }

    @Test func removeClearsSelectionOnlyForCurrent() {
        var accounts = StoredAccounts()
        accounts.upsert(session(wiki))
        accounts.upsert(session(docs))
        accounts.remove(serverURL: wiki)
        #expect(accounts.current?.serverURL == docs)
        accounts.remove(serverURL: docs)
        #expect(accounts.current == nil)
        #expect(accounts.sessions.isEmpty)
        let selected = accounts.select(serverURL: wiki)
        #expect(!selected)
    }

    @Test func storeSavesSelectsAndClearsCurrentOnly() throws {
        let store = SessionStore(keychain: MemorySecretStore())
        try store.save(session(wiki, workspace: "Wiki"))
        try store.save(session(docs, workspace: "Docs"))
        #expect(try store.load()?.workspaceName == "Docs")
        #expect(try store.select(serverURL: wiki)?.workspaceName == "Wiki")
        #expect(try store.load()?.serverURL == wiki)
        try store.clear()
        #expect(try store.load() == nil)
        #expect(try store.loadAccounts().sessions.map(\.serverURL) == [docs])
        try store.remove(serverURL: docs)
        #expect(try store.loadAccounts().sessions.isEmpty)
    }

    @Test func migratesLegacySingleSession() throws {
        let secrets = MemorySecretStore()
        try secrets.save(JSONEncoder().encode(session(wiki, workspace: "Wiki")), account: "session")
        let store = SessionStore(keychain: secrets)
        #expect(try store.load()?.workspaceName == "Wiki")
        #expect(try secrets.load(account: "session") == nil)
        #expect(try secrets.load(account: "accounts") != nil)
    }

    @Test func displayNameFallsBackToHost() {
        #expect(session(wiki).displayName == "wiki.example.com")
        #expect(session(wiki, workspace: "Wiki").displayName == "Wiki")
    }

    /// Sign-outs that wait for their server keep their tokens apart from the sign-ins; an empty list leaves nothing.
    @Test func pendingLogoutsRoundTrip() throws {
        let secrets = MemorySecretStore()
        let store = SessionStore(keychain: secrets)
        try store.save(session(wiki))
        try store.setPendingLogouts([session(docs, token: "gone")])
        #expect(try store.pendingLogouts().map(\.token) == ["gone"])
        #expect(try store.loadAccounts().sessions.map(\.serverURL) == [wiki])
        try store.setPendingLogouts([])
        #expect(try store.pendingLogouts().isEmpty)
        #expect(try secrets.load(account: "pendingLogouts") == nil)
    }

    /// When the sign-ins were last saved (the app ends an earlier install's), and all of them removed at once.
    @Test func signInsKnowWhenTheyWereSavedAndGoAtOnce() throws {
        let store = SessionStore(keychain: MemorySecretStore())
        #expect(try store.accountsSaved() == nil)
        let before = Date.now
        try store.save(session(wiki))
        try store.save(session(docs))
        #expect(try #require(try store.accountsSaved()) >= before)
        try store.removeAll()
        #expect(try store.loadAccounts().sessions.isEmpty)
        #expect(try store.accountsSaved() == nil)
    }
}

/// In-memory stand-in for the keychain.
private final class MemorySecretStore: SecretStore {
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
