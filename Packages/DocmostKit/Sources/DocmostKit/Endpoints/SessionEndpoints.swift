import Foundation

extension Endpoints {
    public enum Sessions {
        public static var list: Endpoint<UserSessionList> { .post("sessions") }

        public struct RevokeBody: Encodable, Sendable {
            public let sessionId: String
        }

        /// The current session can't be revoked here (400); use `auth/logout` for that.
        public static func revoke(sessionId: String) -> Endpoint<NoContent> {
            .post("sessions/revoke", body: RevokeBody(sessionId: sessionId))
        }

        /// Revokes all other sessions.
        public static var revokeAll: Endpoint<NoContent> { .post("sessions/revoke-all") }
    }

    public enum MFA {
        public struct VerifyBody: Encodable, Sendable {
            public let code: String
        }

        /// Enterprise: second sign-in step. The transfer token from the sign-in is sent as the `mfaToken` cookie;
        /// on success `authToken` comes back via Set-Cookie (see `LoginFlow.verifyMFA`).
        public static func verify(code: String, mfaToken: String) -> Endpoint<NoContent> {
            Endpoint(path: "mfa/verify", body: VerifyBody(code: code), headers: ["Cookie": "mfaToken=\(mfaToken)"], requiresAuth: false)
        }

        // The person's own second step (license feature `mfa`; observed on Docmost 0.98.2).

        public struct Status: Decodable, Sendable, Hashable {
            public let isEnabled: Bool
            /// Backup codes not used yet.
            public let backupCodesCount: Int?
        }

        public static var status: Endpoint<Status> { .post("mfa/status") }

        /// What an authenticator app needs: the QR code as a PNG in a data URL, and its key to type.
        public struct Setup: Decodable, Sendable, Hashable {
            public let qrCode: String
            public let manualKey: String

            /// The QR code's image.
            public var qrImage: Data? {
                qrCode.split(separator: ",", maxSplits: 1).last.flatMap { Data(base64Encoded: String($0)) }
            }
        }

        /// A new key each time; it counts from `enable` on.
        public static var setup: Endpoint<Setup> { .post("mfa/setup", body: ["method": "totp"]) }

        public struct BackupCodes: Decodable, Sendable, Hashable {
            public let backupCodes: [String]
        }

        /// Turns the second step on with a code from the authenticator app; the sessions stay.
        public static func enable(code: String) -> Endpoint<BackupCodes> {
            .post("mfa/enable", body: ["verificationCode": code])
        }

        /// New backup codes; the old ones stop working. `password`: nil for someone who has none (`User.hasGeneratedPassword`).
        public static func generateBackupCodes(password: String?) -> Endpoint<BackupCodes> {
            .post("mfa/generate-backup-codes", body: password.map { ["confirmPassword": $0] } ?? [:])
        }

        public static func disable(password: String?) -> Endpoint<NoContent> {
            .post("mfa/disable", body: password.map { ["confirmPassword": $0] } ?? [:])
        }
    }

    public enum SSO {
        public struct LDAPBody: Encodable, Sendable {
            public let username: String
            public let password: String
        }

        /// LDAP sign-in behaves like `auth/login` (`authToken` cookie).
        public static func ldapLogin(providerId: String, username: String, password: String) -> Endpoint<NoContent> {
            .post("sso/ldap/\(providerId)/login", body: LDAPBody(username: username, password: password), requiresAuth: false)
        }

        /// Browser sign-in URL for OIDC/SAML/Google; its redirects end in the web client with the `authToken` cookie.
        public static func browserLoginURL(server: URL, provider: AuthProvider, workspaceId: String?) -> URL {
            switch provider.type {
            case "google":
                let login = server.appending(path: "api/sso/google/login")
                guard let workspaceId, var components = URLComponents(url: login, resolvingAgainstBaseURL: false) else { return login }
                components.queryItems = [URLQueryItem(name: "workspaceId", value: workspaceId)]
                return components.url ?? login
            default:
                return server.appending(path: "api/sso/\(provider.type)/\(provider.id)/login")
            }
        }
    }
}
