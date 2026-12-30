import Foundation

/// Pending is a view filter. It never becomes a stored receipt outcome.
struct ReviewInboxQuery {
    static let pending = "review.pending"
    let term: String
    let filter: String
    var pendingOnly: Bool { filter == Self.pending }

    init(search: String, filter: String) {
        term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        self.filter = filter
    }

    func matches(id: String, client: String, purpose: String, preview: LinkedRequest?) -> Bool {
        guard filter.isEmpty || pendingOnly else { return false }
        if let preview, preview.id != id { return false }
        if term.isEmpty || [id, client, purpose].contains(where: { $0.localizedStandardContains(term) }) {
            return true
        }
        guard let preview else { return false }
        return [preview.identity, preview.signedApplication, preview.query]
            .contains { $0?.localizedStandardContains(term) == true }
            || preview.items.contains { $0.displayTitle.localizedStandardContains(term) }
    }

    // The review window can end before the underlying request times out.
    static func deadline(_ expires: Date, preview: LinkedRequest?) -> Date {
        guard let preview else { return expires }
        return min(expires, Date(timeIntervalSince1970: preview.expires))
    }

    static func seconds(until deadline: Date, at now: Date) -> Int {
        max(0, Int(ceil(deadline.timeIntervalSince(now))))
    }
}
