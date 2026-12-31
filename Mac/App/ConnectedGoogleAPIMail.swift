import Foundation

extension GoogleReader {
    private struct MailID: Decodable { let id: String }
    private struct Profile: Decodable { let historyId: String }
    private struct History: Decodable {
        struct Change: Decodable {
            struct Add: Decodable { let message: MailID; let labelIds: [String]? }
            let id: String
            let messagesAdded, labelsAdded: [Add]?
        }
        let historyId: String
        let nextPageToken: String?
        let history: [Change]?
    }
    private struct Message: Decodable {
        struct Payload: Decodable {
            struct Header: Decodable { let name, value: String }
            let headers: [Header]?
        }
        let id, internalDate: String
        let labelIds: [String]?
        let payload: Payload?
    }

    /// Freeze the head before enumerating the inbox. Concurrent arrivals are replayed
    /// from that head after the host commits the first batch. gmail.metadata forbids q.
    private func firstMail(_ batch: GoogleChanges) async throws -> [String] {
        if !batch.preview {
            let profile: Profile = try await json(.gmail, "profile", [("fields", "historyId")])
            guard UInt64(profile.historyId) != nil else { throw GoogleHTTP.invalid }
            batch.next.history = profile.historyId
        }
        let size = batch.remaining ?? 50
        let rows: [MailID] = try await list(.gmail, "messages", [
            ("labelIds", "INBOX"), ("includeSpamTrash", "false"), ("maxResults", String(size)),
            ("fields", "messages(id),nextPageToken")
        ], first: size)
        return rows.map(\.id)
    }

    private func changes(_ start: String, _ batch: GoogleChanges) async throws -> [String] {
        guard var last = UInt64(start) else { throw GoogleHTTP.invalid }
        var seen = Set<String>(), ids = [String](), extra = Query()
        while true {
            let page: History = try await json(.gmail, "history", [
                ("startHistoryId", start), ("maxResults", "50"), ("labelId", "INBOX"),
                ("historyTypes", "messageAdded"), ("historyTypes", "labelAdded"),
                ("fields", "historyId,nextPageToken,history(id,messagesAdded(message(id)),labelsAdded(message(id),labelIds))")
            ] + extra)
            guard let head = UInt64(page.historyId), head >= last else { throw GoogleHTTP.invalid }
            for entry in page.history ?? [] {
                guard let current = UInt64(entry.id), current > last, current <= head else { throw GoogleHTTP.invalid }
                last = current
                ids += (entry.messagesAdded ?? []).map(\.message.id)
                for addition in entry.labelsAdded ?? [] {
                    guard let labels = addition.labelIds else { throw GoogleHTTP.invalid }
                    if labels.contains("INBOX") { ids.append(addition.message.id) }
                }
                // A history record is atomic. Never checkpoint part of one.
                guard ids.count <= 500 else { throw GoogleHTTP.limit }
                if ids.count >= 100 && current < head {
                    batch.next.history = entry.id
                    batch.hasMore = true
                    batch.notice = String(localized: "还有新邮件，将在下次同步时继续读取。")
                    return ids
                }
            }
            guard let token = page.nextPageToken, !token.isEmpty else {
                batch.next.history = page.historyId
                return ids
            }
            guard seen.insert(token).inserted, seen.count <= 200 else { throw GoogleHTTP.invalid }
            extra = [("pageToken", token)]
        }
    }

    func mail(_ sender: Bool, _ batch: GoogleChanges) async throws {
        let keys: [String]
        if let history = batch.previous.history {
            do { keys = try await changes(history, batch) }
            catch GoogleHTTP.missing {
                batch.notice = String(localized: "Gmail 同步记录已过期，已重新检查收件箱前 50 封邮件，期间部分邮件可能遗漏。")
                keys = try await firstMail(batch)
            }
        } else { keys = try await firstMail(batch) }
        var seen = Set<String>()
        let ids = keys.filter { seen.insert($0).inserted }
        // Keep requests below Gmail's per-user concurrency limit. A failed read
        // discards this proposal, so the next attempt starts at the previous head.
        for start in stride(from: 0, to: ids.count, by: 5) {
            try await withThrowingTaskGroup(of: ConnectedRecord?.self) { group in
                for key in ids.dropFirst(start).prefix(5) {
                    group.addTask { try await self.header(key, sender) }
                }
                var ready = [ConnectedRecord]()
                for try await record in group {
                    if let record { ready.append(record) }
                }
                for row in ready.sorted(by: { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }) {
                    try batch.append(row)
                }
            }
        }
    }

    private func header(_ key: String, _ sender: Bool) async throws -> ConnectedRecord? {
        guard key.wholeMatch(of: #/[a-zA-Z0-9_-]{1,128}/#) != nil else { throw GoogleHTTP.invalid }
        var query: Query = [("format", "metadata"), ("metadataHeaders", "Subject"),
                            ("fields", "id,internalDate,labelIds,payload(headers(name,value))")]
        if sender { query.append(("metadataHeaders", "From")) }
        let message: Message
        do { message = try await json(.gmail, "messages/" + key, query) }
        catch GoogleHTTP.missing { return nil } // Removed between listing and reading.
        guard message.id == key, let ms = Int64(message.internalDate), ms >= 0 else { throw GoogleHTTP.invalid }
        guard message.labelIds?.contains("INBOX") == true else { return nil }
        func field(_ name: String) -> String? {
            message.payload?.headers?.first(where: { $0.name.lowercased() == name })?.value
                .replacing(#/[\r\n]+/#, with: " ")
        }
        let title = field("subject") ?? String(localized: "无主题")
        var link = URLComponents(string: "https://accounts.google.com/AccountChooser")!
        link.queryItems = [URLQueryItem(name: "continue", value: "https://mail.google.com/mail/#all/" + key)]
        return ConnectedRecord(id: recordID(key), title: title, text: sender ? field("from") ?? title : title,
                               date: Date(timeIntervalSince1970: Double(ms) / 1000), url: link.string ?? "")
    }
}
