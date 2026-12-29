import StoreKit
import SwiftUI

/// Voluntary tips for the developer: in-app purchases that unlock nothing and can be bought again.
enum Tips {
    /// As in App Store Connect and DiderotUITests/Tips.storekit.
    static let productIDs = ["small", "medium", "large"].map { "io.github.f1n3d.diderot.tip.\($0)" }

    /// Finishes a paid tip. Returns the thanks, nothing for one that was paid back.
    static func finish(_ tip: VerificationResult<StoreKit.Transaction>) async -> String? {
        // Unverified ones too: a tip unlocks nothing that could be had by a forged one.
        let transaction = tip.unsafePayloadValue
        await transaction.finish()
        return transaction.revocationDate == nil ? String(localized: "Thank you for your support!") : nil
    }

    /// Finishes a tip bought on the tips page. Returns what to say, nothing for a cancelled one.
    static func complete(_ result: Result<Product.PurchaseResult, any Error>) async -> String? {
        switch result {
        case .success(.success(let tip)):
            return await finish(tip)
        case .success(.pending):
            return String(localized: "Your tip is waiting for approval.")
        case .success:
            return nil
        case .failure(let error):
            return error.userMessage
        }
    }
}

/// The tips with their prices. The app asks Apple for nothing unless this page is opened.
struct TipsView: View {
    @State private var tips = RemoteValue<[Product]>()
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: tips.state, retry: load) { tips in
            ThemedList {
                Section {
                    Text("Diderot is free and open source. If you enjoy it, you can support its development with a tip.")
                }
                Section {
                    if tips.isEmpty {
                        Text("Tips aren't available right now.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(tips) { tip in
                        ProductView(tip, prefersPromotionalIcon: false)
                            .productViewStyle(.compact)
                    }
                }
            }
        }
        // With VoiceOver a toast stays, and the same thanks again wouldn't be read out.
        .onInAppPurchaseStart { _ in toast = nil }
        .onInAppPurchaseCompletion { _, result in toast = await Tips.complete(result) }
        .toast($toast)
        .themedScreen()
        .navigationTitle("Support Diderot")
        .toolbarTitleDisplayMode(.inline)
        .task { await load() }
        // Tips that ended elsewhere: approved later by a parent, or paid as the app was closed. Not from the app's start
        // on: there StoreKit asked for an Apple Account right away on a device without one.
        .task {
            await finish(StoreKit.Transaction.unfinished)
            await finish(StoreKit.Transaction.updates)
        }
    }

    private func finish(_ tips: StoreKit.Transaction.Transactions) async {
        for await tip in tips {
            if let thanks = await Tips.finish(tip) { toast = thanks }
        }
    }

    private func load() async {
        await tips.load { try await Product.products(for: Tips.productIDs).sorted { $0.price < $1.price } }
    }
}
