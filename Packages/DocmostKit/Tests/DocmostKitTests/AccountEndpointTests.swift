import Foundation
import Testing
@testable import DocmostKit

/// The person's own account as Docmost took and answered it on a dev instance (0.98.2, December 28, 2026).
struct AccountEndpointTests {
    @Test func bodiesNameWhatChanges() throws {
        #expect(Endpoints.Users.update(name: "Sam").path == "users/update")
        #expect(try body(of: Endpoints.Users.update(name: "Sam")) == ["name": "Sam"])
        #expect(try body(of: Endpoints.Users.update(email: "sam@example.com", password: "secret-1"))
            == ["email": "sam@example.com", "confirmPassword": "secret-1"])
        #expect(try body(of: Endpoints.Users.update(.commentCreated, isOn: false)) == ["notificationCommentCreated": false])

        let password = Endpoints.Auth.changePassword(from: "secret-1", to: "secret-2")
        #expect(password.path == "auth/change-password" && password.requiresAuth)
        #expect(try body(of: password) == ["oldPassword": "secret-1", "newPassword": "secret-2"])

        #expect(try body(of: Endpoints.MFA.setup) == ["method": "totp"])
        #expect(try body(of: Endpoints.MFA.enable(code: "123456")) == ["verificationCode": "123456"])
        #expect(try body(of: Endpoints.MFA.disable(password: "secret-1")) == ["confirmPassword": "secret-1"])
        #expect(try body(of: Endpoints.MFA.generateBackupCodes(password: nil)) == [:], "someone without a password sends none")

        #expect(try body(of: Endpoints.Attachments.removeIcon(.avatar)) == ["type": "avatar"])
        #expect(try body(of: Endpoints.Attachments.removeIcon(.spaceIcon, spaceId: "s1")) == ["type": "space-icon", "spaceId": "s1"])
    }

    /// Every email is on until the person's settings turn it off.
    @Test func notificationsAreOnUntilTurnedOff() throws {
        func user(_ settings: String) throws -> User {
            try JSONDecoding.makeDecoder().decode(User.self, from: Data(#"{"id": "u1", "email": "sam@example.com", "settings": \#(settings)}"#.utf8))
        }
        #expect(try EmailNotification.allCases.allSatisfy(user("null").receives))
        let off = try user(#"{"notifications": {"comment.created": false, "page.updated": true}}"#)
        #expect(EmailNotification.allCases.filter { !off.receives($0) } == [.commentCreated])
    }

    @Test func theQRCodeDecodes() throws {
        let answer = #"{"method": "totp", "qrCode": "data:image/png;base64,UE5H", "manualKey": "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"}"#
        let setup = try JSONDecoding.makeDecoder().decode(Endpoints.MFA.Setup.self, from: Data(answer.utf8))
        #expect(setup.qrImage == Data("PNG".utf8))
    }
}

extension MockedNetworkingTests {
    struct IconUploadTests {
        /// The server reads only the fields that come before the file, and its answer has no envelope.
        @Test func iconUploadNamesItsKindAndSpaceBeforeTheFile() async throws {
            MockURLProtocol.respond(with: .init(body: Data(#"{"id":"a1","fileName":"x.png","type":"space-icon"}"#.utf8)))
            try await TestSupport.mockClient(token: "abc").uploadIcon(
                .spaceIcon, spaceId: "s1", fileName: "logo.png", mimeType: "image/png", data: Data("PNG".utf8))

            let request = try #require(MockURLProtocol.recordedRequests.first)
            #expect(request.url?.absoluteString == "http://localhost:3000/api/attachments/upload-image")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
            let boundary = try #require(request.value(forHTTPHeaderField: "Content-Type")).trimmingPrefix("multipart/form-data; boundary=")
            let expected = "--\(boundary)\r\nContent-Disposition: form-data; name=\"type\"\r\n\r\nspace-icon\r\n"
                + "--\(boundary)\r\nContent-Disposition: form-data; name=\"spaceId\"\r\n\r\ns1\r\n"
                + "--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"logo.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n"
                + "--\(boundary)--\r\n"
            #expect(request.httpBody.map { String(decoding: $0, as: UTF8.self) } == expected)
        }
    }
}
