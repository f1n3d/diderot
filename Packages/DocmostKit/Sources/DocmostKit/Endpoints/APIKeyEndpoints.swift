import Foundation

extension Endpoints {
    /// The person's API keys, or for admins everyone's (license feature `api:keys`).
    public enum APIKeys {
        public struct ListBody: Encodable, Sendable {
            let limit = 100
            let cursor: String?
            let adminView: Bool?
        }

        public static func list(ofEveryone: Bool, cursor: String? = nil) -> Endpoint<Paginated<APIKey>> {
            .post("api-keys", body: ListBody(cursor: cursor, adminView: ofEveryone ? true : nil))
        }

        public struct CreateBody: Encodable, Sendable {
            let name: String
            let expiresAt: Date
            let scopes: [String]?
        }

        /// `readOnly` from Docmost 0.98 on: an older server would make a key that writes too. The answer has the key itself, this once. It lasts three years at most. 403 for members where only admins may
        /// make keys (`WorkspaceSwitch.restrictApiToAdmins`).
        public static func create(name: String, expiresAt: Date, readOnly: Bool) -> Endpoint<APIKey> {
            .post("api-keys/create", body: CreateBody(name: name, expiresAt: expiresAt, scopes: readOnly ? ["read"] : nil))
        }

        public static func rename(id: String, to name: String) -> Endpoint<NoContent> {
            .post("api-keys/update", body: ["apiKeyId": id, "name": name])
        }

        public static func revoke(id: String) -> Endpoint<NoContent> {
            .post("api-keys/revoke", body: ["apiKeyId": id])
        }
    }
}
