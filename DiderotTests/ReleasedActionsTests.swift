import SwiftUI
import Testing
import UIKit
@testable import Diderot

struct ReleasedActionsTests {
    /// Stands for the page, which its refresh and links hold.
    final class Page {
        var refreshes = 0
        var opened: [URL] = []
    }

    struct Content: View {
        let page: Page
        @State private var text = AttributedString("Eins")

        /// Pulls to refresh and taps a link, soon after the page showed. Beside the scroll view, which takes the refresh for
        /// its own pull and hides it from what is in it.
        struct Use: View {
            @Environment(\.refresh) private var refresh
            @Environment(\.openURL) private var openURL

            var body: some View {
                Color.clear.task {
                    try? await Task.sleep(for: .milliseconds(200))
                    openURL(URL(string: "https://example.com")!)
                    await refresh?()
                }
            }
        }

        var body: some View {
            VStack {
                ScrollView { TextEditor(text: $text) }
                Use()
            }
            .modifier(ReleasedActions(refresh: { page.refreshes += 1 }, open: { url, _ in page.opened.append(url) }))
        }
    }

    /// A page whose text was tapped goes once it is left. SwiftUI keeps the environment of its editor, and the page's
    /// refresh and links in there kept the page. While it shows, both work.
    @Test(.timeLimit(.minutes(1))) func aPageWithAnEditorGoesOnceItIsLeft() async throws {
        var page: Page? = Page()
        weak var left = page
        let host = UIHostingController(rootView: AnyView(Content(page: try #require(page))))
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene))
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func textView(in view: UIView) -> UITextView? {
            view as? UITextView ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
        }
        await until(timeout: .seconds(20)) { textView(in: host.view) != nil && left?.refreshes == 1 }
        #expect(left?.refreshes == 1)
        #expect(left?.opened.count == 1)
        #expect(textView(in: host.view)?.becomeFirstResponder() == true)

        host.rootView = AnyView(Color.clear)
        page = nil
        #expect(await until(timeout: .seconds(10)) { left == nil }, "the page stays")
    }
}
