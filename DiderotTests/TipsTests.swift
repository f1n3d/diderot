import Foundation
import StoreKit
import Testing
@testable import Diderot

/// What the tips page says after a tip. Buying one is a UI test (`HomeUITests.test134_Tip`): the unit tests' app
/// starts before a test can set up StoreKit's test store, so the first purchase on a fresh simulator asks for an Apple
/// Account.
struct TipsTests {
    @Test func saysThatATipWaitsForApproval() async {
        #expect(await Tips.complete(.success(.pending)) == "Dein Trinkgeld wartet noch auf die Genehmigung.")
    }

    @Test func saysNothingAboutACancelledTip() async {
        #expect(await Tips.complete(.success(.userCancelled)) == nil)
    }

    @Test func saysWhyATipFailed() async {
        let error = StoreKitError.networkError(URLError(.notConnectedToInternet))
        #expect(await Tips.complete(.failure(error)) == error.localizedDescription)
    }
}
