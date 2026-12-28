import Foundation

extension Endpoints.Users {
    public struct TimeZoneBody: Encodable, Sendable {
        public let timezone: String

        public init(timezone: String) {
            self.timezone = timezone
        }
    }

    /// Sets the signed-in user's time zone (an IANA name, Docmost 0.98; older servers refuse the field).
    public static func update(timezone: String) -> Endpoint<NoContent> {
        .post("users/update", body: TimeZoneBody(timezone: timezone))
    }
}

/// The emails Docmost sends a person; each is on until turned off.
public enum EmailNotification: String, CaseIterable, Sendable {
    case pageUpdated = "page.updated"
    case pageMention = "page.userMention"
    case commentMention = "comment.userMention"
    case commentCreated = "comment.created"
    case commentResolved = "comment.resolved"

    /// What `users/update` calls it; the raw value is its key in the user's settings.
    var field: String {
        switch self {
        case .pageUpdated: "notificationPageUpdates"
        case .pageMention: "notificationPageUserMention"
        case .commentMention: "notificationCommentUserMention"
        case .commentCreated: "notificationCommentCreated"
        case .commentResolved: "notificationCommentResolved"
        }
    }
}

/// The person's own account (observed on Docmost 0.98.2); the answer is the whole person anew. The server's refusals say why (400): a name over 50 characters
/// or with a web address in it, a wrong password, an address someone else has.
extension Endpoints.Users {
    public static func update(name: String) -> Endpoint<User> {
        .post("users/update", body: ["name": name])
    }

    /// Needs the person's password; the session stays.
    public static func update(email: String, password: String) -> Endpoint<User> {
        .post("users/update", body: ["email": email, "confirmPassword": password])
    }

    /// One at a time: the server takes the first in a request and leaves out the rest.
    public static func update(_ notification: EmailNotification, isOn: Bool) -> Endpoint<User> {
        .post("users/update", body: [notification.field: isOn])
    }
}

extension Endpoints.Auth {
    /// At least 8 characters. This session stays, the person's other ones end.
    public static func changePassword(from old: String, to new: String) -> Endpoint<NoContent> {
        .post("auth/change-password", body: ["oldPassword": old, "newPassword": new])
    }
}

extension Endpoints.Spaces {
    /// Makes the person's own space (license feature `spaces:personal`), 403 unless the workspace allows them
    /// (`spaces.allowPersonal` in its settings).
    public static func createPersonal(name: String) -> Endpoint<Space> {
        .post("personal-space/create", body: ["name": name])
    }
}
