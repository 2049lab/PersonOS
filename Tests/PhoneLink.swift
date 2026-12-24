import Foundation

@main enum PhoneLinkCheck {
    @MainActor static func main() async throws {
        let listener = try LinkListener(), pair = try LinkListener()
        defer { listener.stop(); pair.stop() }
        var items = [LinkedItem(id: "demo", kind: "note", title: "花园改造", text: "周日下午去买种子。 #生活/花园/种子", source: "手记", created: Date().timeIntervalSince1970)]
        var requests = [LinkedRequest(id: "example", client: "本地助手", purpose: "安排周日行程", query: "种子", scope: "note",
                                    expires: Date().timeIntervalSince1970 + 180, items: items)]
        let link = try await listener.start(host: "127.0.0.1", name: "测试 Mac") { call in
            switch call.action {
            case .list:
                return LinkReply(items: items.filter { item in
                    (call.scope == "all" || item.kind == call.scope) &&
                    (call.query == "" || item.text.contains(call.query ?? ""))
                })
            case .tags: return LinkReply(tags: ["生活", "生活/花园", "生活/花园/种子", "工作", "工作/访谈"])
            case .history:
                return LinkReply(history: [
                    LinkedAudit(id: "read-1", client: "日程助手", purpose: "整理园艺清单", query: "#生活/花园",
                        scope: "note", device: "iPhone", outcome: "已允许", created: Date().timeIntervalSince1970 - 1500,
                        titles: ["花园改造", "整理工具箱"], candidates: 4, characters: 46, canReview: true),
                    LinkedAudit(id: "read-2", client: "文稿助手", purpose: "整理上周的访谈记录", query: "访谈",
                        scope: "session", device: "Mac", outcome: "已拒绝", created: Date().timeIntervalSince1970 - 3700,
                        titles: [])])
            case .review:
                guard call.id == "read-1", call.position == 0 else { throw LinkFailure("原件已变化。") }
                return LinkReply(items: items.filter { $0.id == "demo" })
            case .pending: return LinkReply(requests: requests)
            case .decide:
                guard requests.first?.id == call.id else { throw LinkFailure("申请已结束。") }
                requests.removeAll()
            case .save:
                items.insert(LinkedItem(id: "iphone-" + call.id!, kind: "note", title: call.text!, text: call.text!, source: "iPhone", created: call.created!), at: 0)
            case .disconnect: break
            default: throw LinkFailure()
            }
            return LinkReply()
        }
        var paired = false
        let invitation = try await pair.start(host: "127.0.0.1", name: "测试 Mac") { call in
            guard !paired, call.action == .pair else { throw LinkFailure("配对码已失效。") }
            paired = true
            return LinkReply(link: link)
        }
        let code = try invitation.invitation()
        if CommandLine.arguments.contains("--simulate") {
            print(code)
            fflush(stdout)
            try await Task.sleep(for: .seconds(300))
            return
        }
        let mac = try await LinkedMac.pair(code: code)
        do { _ = try await LinkedMac.pair(code: code); fatalError("replay") } catch {}
        if let privateHost = ProcessInfo.processInfo.environment["PERSONOS_TEST_PRIVATE_HOST"] {
            precondition(LinkedMac.acceptsPrivateHost(privateHost))
            let remote = LinkedMac(name: mac.name, host: UUID().uuidString.lowercased() + ".local",
                                   port: mac.port, key: mac.key, privateHost: privateHost)
            let state = try await remote.status()
            precondition(state.viaPrivateHost && !state.remote && state.requests.first?.id == requests.first?.id)
            let found = try await remote.list(query: "种子")
            precondition(found == items)
            print("PASS authenticated fallback to private network and read")
        }
        var wrong = link.key
        wrong[0] ^= 1
        do {
            _ = try await LinkedMac(name: mac.name, host: mac.host, port: mac.port, key: wrong).pending()
            fatalError("TLS accepted a wrong credential")
        } catch {}
        // A legacy Mac ignores the optional reader flag and returns a regular page.
        let shelf = try await mac.knowledgeShelf(limit: 40)
        precondition(shelf.cardJSON == nil && shelf.items == [])
        let result = try await mac.list(query: "种子")
        precondition(result == items)
        let pending = try await mac.pending()
        try await mac.decide(id: pending[0].id, allowed: ["demo"])
        precondition(requests.isEmpty)
        try await mac.save(id: UUID(), text: "new note", created: 1234)
        precondition(items.first?.text == "new note")
        try await mac.disconnect()
        print("Phone link TLS tests passed")
    }
}
