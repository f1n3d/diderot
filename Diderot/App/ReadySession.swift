import Foundation
import DocmostKit

/// The server in use, before and after sign-in.
struct ServerInfo: Hashable, Sendable {
    var url: URL
    var workspace: PublicWorkspace?

    var displayName: String { workspace?.name ?? url.host() ?? url.absoluteString }
}

/// Signed-in session.
struct ReadySession: Sendable {
    let server: ServerInfo
    let client: APIClient
    let mediaLoader: MediaLoader
    /// Offline cache for this server's lists, pages and images.
    let cache: DiskCache
    /// This user's changes the server hasn't confirmed yet (`UnsentChanges`).
    let unsentChanges: UnsentStore
    /// Access token, e.g. for WebViews that need the `authToken` cookie.
    let token: String
    var currentUser: CurrentUser
    var entitlements: Entitlements
    /// Docmost version, else the last one this server told; nil if never known (Docmost Cloud, the server's GitHub check
    /// failing or taking too long since the first sign-in).
    var serverVersion: String?
    var tokenClaims: JWTClaims? { JWTClaims(token: token) }
    /// Restored from the cache without reaching the server.
    var restoredOffline = false

    /// The Docmost versions the app names as supported (settings, the notice on read-only pages). Older servers aren't held
    /// back; the newest is the bundled editor's (`Engine/`), and `isNewerThanEditor` goes by it.
    static let oldestSupportedVersion = "0.96"
    static let newestSupportedVersion = "0.99.0"

    /// The server's version if it is newer than the bundled editor's (`newestSupportedVersion`), which could damage
    /// content it doesn't know: pages there open read-only. An unknown version counts as supported. Patch releases
    /// count too: 0.98.1 brought new blocks and a new Yjs layout for tables and footnotes.
    var newerServerVersion: String? { Self.isNewerThanEditor(serverVersion) ? serverVersion : nil }

    /// Docmost 0.97 or newer: tabs, integration links and sorted sub-pages can be added. An unknown version doesn't
    /// count: on an older server they would get lost.
    var hasDocmost097Features: Bool { Self.supportsDocmost097(serverVersion) }

    /// Docmost 0.98 or newer: dates can be added (an older server would drop them).
    var hasDocmost098Features: Bool { Self.supportsDocmost098(serverVersion) }

    /// Docmost 0.98.1 or newer: the web editor no longer writes an empty paragraph after a last block that isn't one, so
    /// the engine doesn't either.
    var hasDocmost0981Features: Bool { Self.supportsDocmost0981(serverVersion) }

    /// Docmost 0.99 or newer: the web editor cuts a cell back that spans more columns than its table has, so the engine
    /// does too.
    var hasDocmost099Features: Bool { Self.supportsDocmost099(serverVersion) }

    /// Whether people may make a space of their own: a license feature, which an admin allows for the workspace.
    var allowsPersonalSpaces: Bool {
        entitlements.has(WorkspaceSwitch.allowPersonalSpaces.feature) && currentUser.workspace.isOn(.allowPersonalSpaces)
    }

    /// Admins and owners manage the workspace, its members and groups.
    var managesWorkspace: Bool { currentUser.user.workspaceRole != .member }

    static func supportsDocmost097(_ version: String?) -> Bool {
        majorMinor(version).map { $0 >= (0, 97) } ?? false
    }

    static func supportsDocmost098(_ version: String?) -> Bool {
        majorMinor(version).map { $0 >= (0, 98) } ?? false
    }

    static func supportsDocmost0981(_ version: String?) -> Bool {
        guard let release = majorMinor(version) else { return false }
        return (release.0, release.1, patch(version) ?? 0) >= (0, 98, 1)
    }

    static func supportsDocmost099(_ version: String?) -> Bool {
        majorMinor(version).map { $0 >= (0, 99) } ?? false
    }

    /// The blocks and inline content a server of this version doesn't know (Engine/FORMAT.md): its web editor deletes them
    /// from a page for everyone. None where the version isn't known: Docmost Cloud, always the newest, names none.
    static func typesUnknown(to version: String?) -> Set<String> {
        guard majorMinor(version) != nil else { return [] }
        var types: Set<String> = []
        if !supportsDocmost097(version) { types.formUnion(["tabs", "integrationCard", "integrationMention"]) }
        if !supportsDocmost098(version) { types.formUnion(["date", "templatePlaceholder", "microsoftFile", "microsoftFolder"]) }
        if !supportsDocmost0981(version) { types.formUnion(["linkCard", "linkMention", "sectionAnchor", "recentlyUpdated", "itemsByLabel"]) }
        if !supportsDocmost099(version) { types.formUnion(["htmlBlock", "cloudFile", "cloudFolder"]) }
        return types
    }

    static func isNewerThanEditor(_ version: String?) -> Bool {
        guard let release = majorMinor(version), let editor = majorMinor(newestSupportedVersion) else { return false }
        return (release.0, release.1, patch(version) ?? 0) > (editor.0, editor.1, patch(newestSupportedVersion) ?? 0)
    }

    private static func majorMinor(_ version: String?) -> (Int, Int)? {
        let parts = version?.trimmingPrefix("v").split(separator: ".").prefix(2).map { Int($0.prefix(while: \.isNumber)) }
        guard let parts, parts.count == 2, let major = parts[0], let minor = parts[1] else { return nil }
        return (major, minor)
    }

    /// The third number, e.g. 1 in `v0.98.1-beta.2`; nil where there is none.
    private static func patch(_ version: String?) -> Int? {
        let parts = version?.trimmingPrefix("v").split(separator: ".")
        guard let parts, parts.count >= 3 else { return nil }
        return Int(parts[2].prefix(while: \.isNumber))
    }
}
