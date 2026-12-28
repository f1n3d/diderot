import CoreImage.CIFilterBuiltins
import Foundation
import Testing
import UIKit
import DocmostKit
@testable import Diderot

/// The authenticator link in the QR code of the two-factor setup: the app opens it without asking, so nothing else may.
struct OTPAuthLinkTests {
    @Test func onlyAnAuthenticatorLinkOpens() throws {
        let link = "otpauth://totp/Docmost:me%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=Docmost"
        #expect(OTPAuthLink.url(inQRCode: try Self.qrCode(link))?.absoluteString == link)
        #expect(OTPAuthLink.url(inQRCode: try Self.qrCode("https://example.com")) == nil)
        #expect(OTPAuthLink.url(inQRCode: Data("no image".utf8)) == nil)
    }

    private static func qrCode(_ text: String) throws -> Data {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        let code = try #require(filter.outputImage).transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        // With the light border a reader needs.
        let whole = code.composited(over: CIImage(color: .white).cropped(to: code.extent.insetBy(dx: -40, dy: -40)))
        let image = try #require(CIContext().createCGImage(whole, from: whole.extent))
        return try #require(UIImage(cgImage: image).pngData())
    }
}

extension AppSessionRaceTests {
    /// Changes to the person's account (`AccountView`).
    @Suite struct Account: SessionStubbing {
        let store = SessionStore(keychain: MemorySecretStore())

        /// The server's answer to a change shows, without another request that could fail.
        @Test func aChangeShowsAtOnce() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.body.withLock { $0 = #"{"data": {"id": "u1", "name": "New Name", "email": "me@example.com"}}"# }
            try await session.change(Endpoints.Users.update(name: "New Name"))
            #expect(session.ready?.currentUser.user.name == "New Name")
            #expect(session.ready?.currentUser.workspace.name == "Docs")
            #expect(StubURLProtocol.requests.withLock { $0 } == ["a.example.com/api/users/update"])
        }

        @Test func aRefusedChangeThrows() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.status.withLock { $0 = 400 }
            StubURLProtocol.body.withLock { $0 = #"{"message": "Name is too long", "statusCode": 400}"# }
            await #expect { try await session.change(Endpoints.Users.update(name: "New Name")) } throws: {
                $0.userMessage.contains("Name is too long")
            }
            #expect(session.ready?.currentUser.user.name != "New Name")
        }

        /// A new picture the server took but doesn't name again: the message says it is saved.
        @Test func aPictureSavedUnseenSaysSo() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.beforeNextAnswerFor.withLock { $0 = "a.example.com/api/users/me" }
            StubURLProtocol.beforeNextAnswer.withLock { $0 = { StubURLProtocol.status.withLock { $0 = 500 } } }
            await #expect(throws: SavedUnseen.self) { try await session.changeIcon(.avatar, to: nil) }
        }
    }
}
