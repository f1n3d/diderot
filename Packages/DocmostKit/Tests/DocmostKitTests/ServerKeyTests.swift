import Foundation
import Testing
@testable import DocmostKit

/// One server however its URL is spelled (`ServerKey`, `Origin`).
struct ServerKeyTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    @Test func oneServerHoweverSpelled() {
        #expect(ServerKey(url("https://Wiki.example.com:443/")) == ServerKey(url("https://wiki.example.com")))
        #expect(ServerKey(url("HTTP://wiki.example.com:80")) == ServerKey(url("http://wiki.example.com")))
        #expect(ServerKey(url("http://wiki.example.com")) != ServerKey(url("https://wiki.example.com")))
        #expect(ServerKey(url("https://wiki.example.com:8443")) != ServerKey(url("https://wiki.example.com")))
        #expect(ServerKey(url("https://other.example.com")) != ServerKey(url("https://wiki.example.com")))
    }

    @Test func originsFillInTheDefaultPort() {
        #expect(Origin(url("https://Wiki.example.com/p/x")).port == 443)
        #expect(Origin(url("http://wiki.example.com")).port == 80)
        #expect(Origin(url("mailto:jane@example.com")).port == nil)
        #expect(Origin(url("https://wiki.example.com:443/a")) == Origin(url("https://WIKI.example.com/b")))
    }

}
