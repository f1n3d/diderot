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

        /// The app shows the person's new name as soon as the server has it.
        @Test func aChangeShowsAtOnce() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.body.withLock {
                $0 = #"{"data": {"user": {"id": "u1", "name": "New Name", "email": "me@example.com"}, "workspace": {"id": "w1", "name": "W"}}}"#
            }
            try await session.change(Endpoints.Auth.changePassword(from: "old", to: "new password"))
            #expect(session.ready?.currentUser.user.name == "New Name")
        }

        /// A refused change says why, and nothing is asked again.
        @Test func aRefusedChangeThrows() async throws {
            let session = try await sessionOnA()
            StubURLProtocol.requests.withLock { $0 = [] }
            StubURLProtocol.status.withLock { $0 = 400 }
            StubURLProtocol.body.withLock { $0 = #"{"message": "Current password is incorrect", "statusCode": 400}"# }
            await #expect { try await session.change(Endpoints.Auth.changePassword(from: "wrong", to: "new password")) } throws: {
                $0.userMessage.contains("Current password is incorrect")
            }
            #expect(StubURLProtocol.requests.withLock { $0 } == ["a.example.com/api/auth/change-password"])
        }
    }
}
