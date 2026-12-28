import SwiftUI
import DocmostKit

/// What happened in the workspace, for its owners to read (license feature `audit:logs`), the newest first.
struct AuditLogView: View {
    @Environment(AppSession.self) private var session
    /// One list per kind asked for: `ProfileListing` keeps its question.
    @State private var log = Self.listing(of: nil)
    @State private var kind: String?
    @State private var retentionDays: Int?
    @State private var toast: String?

    var body: some View {
        AsyncContentView(state: log.state, retry: load) { entries in
            ThemedList {
                Section {
                    ForEach(entries) { AuditEntryRow(entry: $0) }
                    if log.hasMore {
                        LoadMoreRow(isLoading: log.isLoadingMore) {
                            guard let ready = session.ready else { return }
                            if let error = await log.loadMore(session: session, of: ready) { toast = error.userMessage }
                        }
                        .accessibilityIdentifier("audit-more")
                    }
                } footer: {
                    if let retentionDays {
                        Text("The server keeps entries for \(Duration.seconds(retentionDays * 86_400).formatted(.units(allowed: [.days], width: .wide))).")
                    }
                }
            }
            .refreshable { await load() }
            .overlay { if entries.isEmpty { ContentUnavailableView("Nothing here yet", systemImage: "list.bullet.clipboard") } }
        }
        .navigationTitle("Activity Log")
        .themedScreen()
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            Menu("Filter", systemImage: kind == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") {
                Picker("Filter", selection: $kind) {
                    Text("All").tag(String?.none)
                    ForEach(Self.kinds, id: \.name) { Text($0.title).tag(Optional($0.name)) }
                }
            }
            .accessibilityIdentifier("audit-filter")
        }
        .toast($toast)
        .task(id: kind) {
            log = Self.listing(of: kind)
            await load()
        }
    }

    /// The kinds the server names (`resourceType`) that people look for.
    private static let kinds: [(name: String, title: LocalizedStringKey)] = [
        ("workspace", "Workspace"), ("user", "Members"), ("group", "Groups"), ("space", "Spaces"), ("space_member", "Access to Spaces"),
        ("page", "Pages"), ("share", "Shared Pages"), ("comment", "Comments"), ("api_key", "API Keys"),
    ]

    private static func listing(of kind: String?) -> ProfileListing<AuditEntry> {
        ProfileListing { Endpoints.Audit.list(of: kind, cursor: $0) }
    }

    private func load() async {
        guard let ready = session.ready else { return }
        async let retention = try? session.load(Endpoints.Audit.retention, of: ready)
        if let error = await log.load(session: session, of: ready) { toast = error.userMessage }
        if let days = await retention?.retentionDays { retentionDays = days }
    }
}

private struct AuditEntryRow: View {
    let entry: AuditEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // An event a newer server adds shows by its name there.
            if let title = AuditEvent.title(entry.event) { Text(title) } else { Text(verbatim: entry.event) }
            if let subject = entry.subject, !subject.isEmpty, subject != entry.actor?.name {
                Text(subject).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
            }
            Text([entry.actor?.name, entry.createdAt?.formatted(date: .abbreviated, time: .shortened), entry.ipAddress]
                .compactMap(\.self).joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("audit-\(entry.event)")
    }
}

nonisolated enum AuditEvent {
    /// Docmost's events (0.98.2) in words; nil for one it doesn't have.
    static func title(_ event: String) -> LocalizedStringResource? {
        switch event {
        case "announcement.archived": "Announcement archived"
        case "announcement.created": "Announcement created"
        case "announcement.deleted": "Announcement deleted"
        case "announcement.unarchived": "Announcement shown again"
        case "announcement.updated": "Announcement changed"
        case "api_key.created": "API key created"
        case "api_key.deleted": "API key revoked"
        case "api_key.updated": "API key renamed"
        case "attachment.deleted": "File deleted"
        case "attachment.uploaded": "File uploaded"
        case "base.form_share.updated": "Form sharing changed"
        case "base.property.updated": "Database field changed"
        case "comment.created": "Comment written"
        case "comment.deleted": "Comment deleted"
        case "comment.reopened": "Comment reopened"
        case "comment.resolved": "Comment resolved"
        case "comment.updated": "Comment changed"
        case "group.created": "Group created"
        case "group.deleted": "Group deleted"
        case "group.member_added": "Member added to group"
        case "group.member_removed": "Member removed from group"
        case "group.updated": "Group changed"
        case "integration.connected": "Integration account connected"
        case "integration.disconnected": "Integration account disconnected"
        case "integration.installed": "Integration installed"
        case "integration.uninstalled": "Integration removed"
        case "license.activated": "License activated"
        case "license.removed": "License removed"
        case "oauth_client.registered": "App registered for sign-in"
        case "oauth_grant.created": "App given access"
        case "oauth_grant.revoked": "App access taken back"
        case "page.approval_rejected": "Page approval declined"
        case "page.approval_requested": "Page approval requested"
        case "page.created": "Page created"
        case "page.deleted": "Page deleted permanently"
        case "page.duplicated": "Page duplicated"
        case "page.exported": "Page exported"
        case "page.imported": "Page imported"
        case "page.marked_obsolete": "Page marked obsolete"
        case "page.moved_to_space": "Page moved to another space"
        case "page.permission_added": "Page access given"
        case "page.permission_removed": "Page access removed"
        case "page.permission_role_changed": "Page access changed"
        case "page.restored": "Page restored"
        case "page.restricted": "Page restricted"
        case "page.restriction_removed": "Page restriction lifted"
        case "page.trashed": "Page moved to trash"
        case "page.verification_created": "Page verification set up"
        case "page.verification_invalidated": "Page verification lost by a change"
        case "page.verification_removed": "Page verification removed"
        case "page.verification_updated": "Page verification changed"
        case "page.verified": "Page verified"
        case "page.verifier_added": "Page verifier added"
        case "page.verifier_removed": "Page verifier removed"
        case "scim_token.created": "SCIM token created"
        case "scim_token.deleted": "SCIM token deleted"
        case "scim_token.updated": "SCIM token changed"
        case "share.created": "Page shared publicly"
        case "share.deleted": "Public link deleted"
        case "siem_destination.created": "SIEM destination created"
        case "siem_destination.deleted": "SIEM destination deleted"
        case "siem_destination.test": "SIEM destination tested"
        case "siem_destination.updated": "SIEM destination changed"
        case "space.archived": "Space archived"
        case "space.created": "Space created"
        case "space.deleted": "Space deleted permanently"
        case "space.exported": "Space exported"
        case "space.member_added": "Member added to space"
        case "space.member_removed": "Member removed from space"
        case "space.member_role_changed": "Role in space changed"
        case "space.restored": "Space restored"
        case "space.trashed": "Space deleted"
        case "space.unarchived": "Space taken out of the archive"
        case "space.updated": "Space changed"
        case "sso.provider_created": "Single sign-on set up"
        case "sso.provider_deleted": "Single sign-on removed"
        case "sso.provider_updated": "Single sign-on changed"
        case "template.created": "Template created"
        case "template.deleted": "Template deleted"
        case "template.updated": "Template changed"
        case "user.activated": "Member activated"
        case "user.created": "Member joined"
        case "user.deactivated": "Member deactivated"
        case "user.deleted": "Member deleted"
        case "user.login": "Signed in"
        case "user.login_failed": "Sign-in failed"
        case "user.logout": "Signed out"
        case "user.mfa_backup_code_generated": "Backup codes created"
        case "user.mfa_disabled": "Two-factor authentication turned off"
        case "user.mfa_enabled": "Two-factor authentication turned on"
        case "user.password_changed": "Password changed"
        case "user.password_reset": "Password reset"
        case "user.password_reset_requested": "Password reset requested"
        case "user.role_changed": "Role changed"
        case "user.updated": "Account changed"
        case "workspace.created": "Workspace created"
        case "workspace.invite_created": "Invitation sent"
        case "workspace.invite_resent": "Invitation sent again"
        case "workspace.invite_revoked": "Invitation revoked"
        case "workspace.updated": "Workspace changed"
        default: nil
        }
    }
}
