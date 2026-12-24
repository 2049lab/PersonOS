import Foundation

/// Owner-facing scope only. A paired phone can revoke an active grant without
/// receiving the credential, the excerpt digests or any additional excerpts.
struct LinkedGrant: Codable, Identifiable, Sendable, Equatable {
    let id, identity, purpose, query, scope: String
    let expires: Double
    let count, limit: Int
    let tag: String?
}
