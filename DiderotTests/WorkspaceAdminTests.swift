import Foundation
import Synchronization
import Testing
import DocmostKit
@testable import Diderot

/// What is typed or pasted into the invitation's address field.
struct InviteAddressesTests {
    @Test func addressesComeApart() {
        #expect(InviteAddresses.emails(in: "Sam@Example.com, alex@example.com;kim@mail.example.org\n sam@example.com")
            == ["sam@example.com", "alex@example.com", "kim@mail.example.org"])
        #expect(InviteAddresses.emails(in: "").isEmpty)
        #expect(InviteAddresses.emails(in: "sam@example.com, alex@").isEmpty, "one address is still being typed")
    }
}

extension AppSessionRaceTests {
    /// Changes to the workspace and the person, whose answers each hold everything.
    @Suite struct WorkspaceChanges: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// Two switches flipped quickly: the second goes out once the first has its answer, and the last answer shows.
        @Test func changesGoOneAfterAnother() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.requests.withLock { $0 = [] }
            let sentMeanwhile = Mutex<Int?>(nil)
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "w1", "name": "First"}}"# }
            StubURLProtocol.beforeNextAnswer.withLock {
                $0 = {
                    try? await Task.sleep(for: .milliseconds(200))
                    sentMeanwhile.withLock { $0 = StubURLProtocol.requests.withLock(\.count) }
                }
            }
            async let first: Void = session.change(Endpoints.Workspace.update(.disableExport, isOn: true))
            async let second: Void = session.change(Endpoints.Workspace.update(.allowPersonalSpaces, isOn: true))
            _ = try await (first, second)
            #expect(sentMeanwhile.withLock { $0 } == 1)
            #expect(StubURLProtocol.requests.withLock(\.count) == 2)
            #expect(session.ready?.currentUser.workspace.name == "First" && session.ready?.currentUser.user.id == "u1")
            #expect(session.accounts.first { $0.serverURL == a }?.workspaceName == "First", "the menu's server list")
        }
    }
}
