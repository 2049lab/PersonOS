import Foundation

// swiftc -j 2 -parse-as-library Link/*.swift Mac/Access/ReviewInboxQuery.swift Tests/ReviewInboxCheck.swift -o .build/review-inbox-check
@main enum ReviewInboxCheck {
    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expires = now.addingTimeInterval(90)
        let item = LinkedItem(id: "one", kind: "note", title: "Glasshouse", text: "private excerpt",
                              source: "Notes", created: now.timeIntervalSince1970)
        let preview = LinkedRequest(id: "ticket-a", client: "Example", purpose: "Plan a visit",
                                    query: "orchids", scope: "note", expires: now.timeIntervalSince1970 + 12.1,
                                    items: [item], identity: "Garden", signedApplication: "Sample App")

        func matches(_ term: String, _ result: String = "", loading: Bool = false) -> Bool {
            ReviewInboxQuery(search: term, filter: result).matches(id: preview.id, client: preview.client,
                purpose: preview.purpose, preview: loading ? nil : preview)
        }
        for term in ["", "   ", "TICKET-A", "example", " visit "] {
            precondition(matches(term, loading: true))
            precondition(matches(term, ReviewInboxQuery.pending))
        }
        for term in ["garden", "sample app", "orchids", "Glasshouse"] {
            precondition(!matches(term, loading: true))
            precondition(matches(term))
        }
        precondition(!matches("private excerpt"))
        let pending = ReviewInboxQuery(search: "", filter: ReviewInboxQuery.pending)
        precondition(pending.pendingOnly)
        precondition(!pending.matches(id: "ticket-b", client: preview.client, purpose: preview.purpose, preview: preview))
        for result in ["已允许", "自动允许", "已拒绝", "已超时", "已取消", "已断开", "已撤销", "云端领取"] {
            precondition(!matches("", result))
            precondition(!ReviewInboxQuery(search: "", filter: result).pendingOnly)
        }

        precondition(ReviewInboxQuery.deadline(expires, preview: nil) == expires)
        let deadline = ReviewInboxQuery.deadline(expires, preview: preview)
        precondition(ReviewInboxQuery.seconds(until: deadline, at: now) == 13)
        precondition(ReviewInboxQuery.seconds(until: deadline, at: deadline) == 0)
        precondition(ReviewInboxQuery.seconds(until: deadline, at: expires) == 0)
        precondition(ReviewInboxQuery.deadline(now, preview: preview) == now)
        print("PASS pending filters, loading, preview search, ticket isolation and expiry")
    }
}
