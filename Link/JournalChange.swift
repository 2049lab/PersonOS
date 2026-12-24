import Foundation

/// Only manual journal text crosses this channel. Version zero creates a phone note.
/// The Mac issues monotonic versions and returns its current value on a stale write.
struct JournalChange: Codable, Sendable, Equatable {
    static let pageSize = 24
    static let maxLength = 8_000

    let id: String
    let version: Int64
    var text: String
    let created: Double
    var removed: Bool?
    var deletedAt: Double?
    var restoreFrom: Double?
    var purged: Bool?

    static let retention: TimeInterval = 30 * 24 * 60 * 60

    func deleting(at date: Double) -> Self {
        var copy = self
        copy.removed = true
        copy.deletedAt = date
        copy.restoreFrom = nil
        return copy
    }

    func restoring() -> Self {
        var copy = self
        copy.restoreFrom = deletedAt
        copy.deletedAt = nil
        copy.removed = nil
        return copy
    }
}
