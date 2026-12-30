import Foundation

@main enum ChatEvidenceCheck {
    @MainActor static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil,
              !FileManager.default.fileExists(atPath: Library.support.path) else {
            throw LocalFailure("Use an isolated, fresh PERSONOS_HOME.")
        }
        let term = "报销📎"
        let sentence = "新的报销📎流程已经确认。"
        let body = " \n🧩引子。\n" + sentence + "无关的尾句。"
        var turns = Array(repeating: SessionTurn(role: "assistant", text: "无关", at: 1), count: 202)
        turns[100] = SessionTurn(role: "user", text: body, at: 2)
        let hit = OriginalVectors.Hit(item: "demo", kind: "引文", segment: "demo", version: 1,
            excerpt: sentence, citations: [.init(id: "turn-100", role: "user", at: "1970-01-01T00:00:02Z",
                offset: " \n🧩引子。\n".unicodeScalars.count, length: sentence.unicodeScalars.count)], raw: true)
        let quote = ChatEvidence.find(in: turns, query: term, hit: nil)
        precondition(quote.count == 1 && quote.first?.index == 100 && quote.first?.text == sentence)
        precondition(ChatEvidence.find(in: turns, query: "异义词", hit: hit).first?.text == sentence)
        let browser = OriginalVectors.Hit(item: "web", kind: "语义相近", segment: "web", version: 1,
            excerpt: sentence, citations: nil, raw: true)
        let browserQuote = ChatEvidence.find(in: turns, query: "出差开销", hit: browser)
        precondition(browserQuote.first?.index == 100 && browserQuote.first?.text == sentence)
        turns[110] = turns[100]
        precondition(ChatEvidence.find(in: turns, query: "出差开销", hit: browser).isEmpty)
        precondition(ChatEvidence.find(in: turns, query: "报销 确认", hit: nil).map(\.index) == [100, 110])
        let row = DBRow(values: ["item_id":"demo", "kind":"conversation", "version":"1", "body":body])
        let agent = try AgentReference(hit: hit, row: row, turns: turns)
        let approved = try agent.excerpt(row, topic: term, turns: turns)
        precondition(approved.text == sentence)
        let pin = String(repeating: "a", count: 64)
        let directory = SourceDirectory(source: .wechat)
        let folder = HiSource.wechat.folder
        func sample(_ file: URL, imported: Bool) throws -> SQL {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let db = try SQL(file)
            try db.run("CREATE TABLE chats(id TEXT PRIMARY KEY,title TEXT)")
            try db.run("INSERT INTO chats VALUES('chat','松果组'),('blocked','其他组')")
            try db.run("CREATE TABLE messages(chat TEXT,mid TEXT,sent INTEGER,sender TEXT,body TEXT,PRIMARY KEY(chat,mid))")
            try db.run("INSERT INTO messages VALUES('chat','a',1001,'甲','第一条'),('chat','b',1001,'乙',?),('chat','c',1001,'丙','第三条')", [body])
            if imported {
                try db.run("CREATE TABLE owner(id INTEGER,account TEXT)")
                try db.run("INSERT INTO owner VALUES(1,?)", [pin])
            } else {
                try db.run("INSERT INTO messages VALUES('blocked','b',9001,'不应显示',?)", [body])
                try db.run("CREATE VIEW eligible AS SELECT * FROM chats WHERE id='chat'")
            }
            return db
        }
        let live = try sample(directory.database(pin), imported: false)
        let local = try sample(WeChatImport.database, imported: true)
        try Data(pin.utf8).write(to: folder.appendingPathComponent("connected"))
        let enabled = folder.appendingPathComponent("enabled")
        let paused = await WeChatSearch.search(term)
        precondition(paused.count == 1 && paused[0].imported)
        try Data(pin.utf8).write(to: enabled)
        let hits = await WeChatSearch.search(term)
        precondition(hits.count == 2 && hits[0].id != hits[1].id)
        precondition(hits.allSatisfy { $0.excerpt == sentence && $0.sender == "乙" && $0.title == "松果组" })
        let active = hits.first { !$0.imported }!
        let model = PersonModel()
        var presented = 0
        model.revealResult = { presented += 1 }
        model.openSearch()
        model.revealWeChat(active)
        precondition(model.actionPanel == .closed && presented == 1 && model.wechatDetail == active)
        model.route(.timeline)
        precondition(model.wechatDetail == nil)
        model.revealWeChat(active)
        model.suspendReads()
        precondition(model.wechatDetail == nil && presented == 2)
        let neighbors = try await WeChatSearch.context(active)
        precondition(neighbors.map(\.mid) == ["a", "b", "c"])
        let combined = await WeChatSearch.search("松果组 报销", limit: 1)
        precondition(combined.count == 1 && combined[0].excerpt == sentence)
        let tag = await WeChatSearch.search("#报销")
        precondition(tag.isEmpty)
        try Data(String(repeating: "b", count: 64).utf8).write(to: enabled)
        let switched = try? await WeChatSearch.context(active)
        precondition(switched == nil)
        try Data(pin.utf8).write(to: enabled)
        try live.run("UPDATE messages SET sent=sent+1 WHERE mid='b'")
        let retimed = try? await WeChatSearch.context(active)
        precondition(retimed == nil)
        try live.run("UPDATE messages SET sent=sent-1 WHERE mid='b'")
        try live.run("DELETE FROM chats WHERE id='chat'")
        try local.run("UPDATE messages SET body='已更新' WHERE mid='b'")
        for prior in hits {
            let stale = try? await WeChatSearch.context(prior)
            precondition(stale == nil)
        }
        let missing = await WeChatSearch.search(term)
        precondition(missing.isEmpty)
        print("PASS chat sentence, raw scalar anchors, WeChat account scope, disjoint imports, same-time neighbors and stale citations")
    }
}
