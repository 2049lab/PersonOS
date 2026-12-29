import Foundation

// Build with Mac/Shared/*.swift, Link/ContextTags.swift and Hub/connectors/weflow/mac/WeChatImport.swift.
@main enum WeChatImportCheck {
    static func main() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = dir.appendingPathComponent("batch/001")
        let db = dir.appendingPathComponent("library/messages.sqlite3")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func put(_ key: String, _ kind: Int, owner: String = "example", body: String = "第一条",
                 empty: Bool = false, chat: String? = nil, title: String = "示例") throws {
            let row: [String: Any] = [
                "id": "same", "conversation_id": chat ?? key, "category": "text",
                "direction": kind, "sender_name": "小雨", "sender_id": "sample",
                "sent_at_unix_ms": 1700000000123, "display_text": body
            ]
            let value: [String: Any] = ["version": 1, "account_id": owner,
                "conversation": ["kind": kind, "id": key, "display_name": title],
                "messages": empty ? [] : [row]]
            try JSONSerialization.data(withJSONObject: value).write(to: source.appendingPathComponent(key + ".json"))
        }
        let batch = source.deletingLastPathComponent()
        try put("a", 1)
        try put("b", 2)
        try put("c", 1, empty: true)
        let preview = try WeChatImport.preview(batch, comparing: db)
        precondition(preview.added == 2 && preview.chats == 3 && !FileManager.default.fileExists(atPath: db.path))
        let first = try WeChatImport.load(batch, into: db, expected: preview)
        precondition(first.chats == 3 && first.messages == 2)
        let repeatPreview = try WeChatImport.preview(batch, comparing: db)
        precondition(repeatPreview.duplicates == 2 && repeatPreview.added == 0)
        try put("b", 2, body: "更新")
        let changed = try WeChatImport.preview(batch, comparing: db)
        precondition(changed.changed == 1 && changed.duplicates == 1)
        do {
            _ = try WeChatImport.load(batch, into: db, expected: repeatPreview)
            fatalError("Unexpected commit after file changed")
        } catch is LocalFailure {}
        let check = try WeChatImport.preview(batch, comparing: db)
        precondition(check == changed)
        let second = try WeChatImport.load(batch, into: db)
        precondition(second.messages == 2)
        try put("a", 1, title: "改名")
        try put("c", 2, empty: true)
        let metadata = try WeChatImport.preview(batch, comparing: db)
        precondition(metadata.changed == 2 && metadata.duplicates == 2)
        _ = try WeChatImport.load(batch, into: db, expected: metadata)
        let metadataRepeat = try WeChatImport.preview(batch, comparing: db)
        precondition(metadataRepeat.changed == 0 && metadataRepeat.duplicates == 2)

        // Keep the compared counts identical but change the actual target values.
        try put("b", 2, body: "待写入")
        let stale = try WeChatImport.preview(batch, comparing: db)
        try SQL(db).run("UPDATE messages SET body='较新版本' WHERE chat='b'")
        do {
            _ = try WeChatImport.load(batch, into: db, expected: stale)
            fatalError("Stale preview overwrote a changed message")
        } catch is LocalFailure {}
        let body = try SQL(db, readOnly: true).run("SELECT body FROM messages WHERE chat='b'").first?["body"]
        precondition(body == "较新版本")
        let beforeRename = try WeChatImport.preview(batch, comparing: db)
        try SQL(db).run("UPDATE chats SET title='其他窗口' WHERE id='c'")
        do {
            _ = try WeChatImport.load(batch, into: db, expected: beforeRename)
            fatalError("Stale preview overwrote a chat rename")
        } catch is LocalFailure {}
        let title = try SQL(db, readOnly: true).run("SELECT title FROM chats WHERE id='c'").first?["title"]
        precondition(title == "其他窗口")
        try put("a", 1)
        try put("b", 2, body: "更新")
        try put("c", 1, empty: true)
        let refreshed = try WeChatImport.preview(batch, comparing: db)
        try SQL(db).run("INSERT INTO chats VALUES('outside','无关会话',1)")
        let merged = try WeChatImport.load(batch, into: db, expected: refreshed)
        precondition(merged.chats == 4 && merged.messages == 2)
        let partial = db.deletingLastPathComponent().appendingPathComponent("partial.sqlite3")
        try SQL(partial).run("CREATE TABLE owner(id INTEGER PRIMARY KEY, account TEXT)")
        try SQL(partial).run("INSERT INTO owner VALUES(1,'other')")
        do {
            _ = try WeChatImport.load(batch, into: partial)
            fatalError("An incomplete database bypassed the account check")
        } catch is LocalFailure {}
        func reject() throws {
            do {
                _ = try WeChatImport.load(batch, into: db)
                fatalError("Unexpected commit")
            } catch is LocalFailure {}
            let rows = try SQL(db, readOnly: true).run("SELECT * FROM messages ORDER BY chat")
            precondition(rows.count == 2 && rows[0]["body"] == "第一条" && rows[0]["sender"] == "小雨")
            precondition(rows[1]["body"] == "更新" && rows[1]["sent"] == "1700000000123" && rows[1]["sender"] == "我")
        }
        try put("a", 1, body: "不得写入")
        try put("z", 2, owner: "other")
        try reject()
        try put("z", 3)
        try reject()
        try put("z", 1, chat: "a")
        try reject()
        print("PASS offline WeFlow import, preview conflicts, chat changes, idempotence, scope, timestamp, author and rollback")
    }
}
