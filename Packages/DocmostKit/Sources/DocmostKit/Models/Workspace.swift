import Foundation

public struct Workspace: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let logo: String?
    public let memberCount: Int?
    /// People sign in through SSO only.
    public let enforceSso: Bool?
    /// Everyone must have a second sign-in step.
    public let enforceMfa: Bool?
    /// Days until the trash deletes for good; nil for Docmost's own 30.
    public let trashRetentionDays: Int?
    /// The workspace's settings as `users/me` gives them, e.g. `export.disabled` (license feature `export:controls`,
    /// Docmost 0.98); nil where none were set.
    public let settings: JSONValue?
}

/// Response of `POST /api/workspace/public`; available without sign-in.
public struct PublicWorkspace: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let logo: String?
    public let enforceSso: Bool?
    public let authProviders: [AuthProvider]?

    public var providers: [AuthProvider] { authProviders ?? [] }
    public var requiresSso: Bool { enforceSso ?? false }
}

/// SSO provider (Enterprise edition). `type` is `oidc`, `saml`, `google` or `ldap`.
public struct AuthProvider: Codable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let type: String

    public var isLDAP: Bool { type == "ldap" }
}

/// Response of `POST /api/version`. Without data when the server's own GitHub release check fails (e.g. rate limited).
public struct ServerVersion: Decodable, Sendable, Hashable {
    public let currentVersion: String?
}

/// Response of `POST /api/workspace/entitlements`. Community edition: `{cloud: false, tier: "free", features: []}`.
public struct Entitlements: Codable, Sendable, Hashable {
    public let tier: String
    public let features: [String]

    public static let community = Entitlements(tier: "free", features: [])

    public func has(_ feature: String) -> Bool {
        features.contains(feature)
    }
}
