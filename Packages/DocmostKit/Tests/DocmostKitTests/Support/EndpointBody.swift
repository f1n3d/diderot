import Foundation
@testable import DocmostKit

/// The body as the client sends it.
func body(of endpoint: Endpoint<some Decodable & Sendable>) throws -> [String: JSONValue] {
    try JSONDecoder().decode([String: JSONValue].self, from: JSONDecoding.makeEncoder().encode(endpoint.body))
}
