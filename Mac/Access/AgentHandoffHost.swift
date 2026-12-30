import Foundation

/// A distinct RPC prevents an older host from treating a project selector as
/// free text. It accepts no path, arbitrary scope, source device or session ID.
struct AgentHandoffRead: Codable, Sendable {
    enum Route: String, Codable, Sendable { case mcp, node }
    let route: Route
    let selector: String
    let limit: Int
    let receiver: LocalAgent?

    func request() throws -> AgentHandoff {
        guard selector.utf8.count <= 1024, (1...20).contains(limit),
              let value = AgentHandoff(selector) else { throw LinkFailure("交接项目或条数无效。") }
        return value
    }

    func checked(_ reply: PersonalHostReply) throws -> [LinkedItem] {
        let request = try request()
        guard let rows = reply.handoffs, rows.count <= limit, Set(rows.map(\.id)).count == rows.count
        else { throw LinkFailure("请检查主机版本和交接权限。") }
        return try rows.map { item in
            guard item.kind == "session", item.created.isFinite, item.created > request.since,
                  item.id.wholeMatch(of: #/(session|studio)-[0-9a-f]{64}/#) != nil,
                  item.title.hasPrefix(request.project + " · "), item.title.utf16.count <= 320,
                  item.text.unicodeScalars.count <= LinkedItem.excerptLimit,
                  let split = item.text.firstIndex(where: \.isNewline),
                  let writer = AgentHandoff.writers.first(where: { item.text[..<split] == request.header($0) }),
                  item.source == writer.name || item.source.hasPrefix(writer.name + " · 节点 "),
                  item.source.utf16.count <= 64,
                  !item.text[item.text.index(after: split)...].contains("#handoff/")
            else { throw LinkFailure("主机交接内容与申请不符。") }
            return LinkedItem(id: item.id, kind: item.kind, title: item.title, text: item.text,
                              source: "个人主机 · " + item.source, created: item.created)
        }
    }

    func fromNode(_ peer: PersonalHostPeer) async throws -> [LinkedItem] {
        guard route == .node, peer.rights == [.collect] else { throw LinkFailure() }
        _ = try request()
        return try checked(await peer.call(.handoff(self)))
    }
}

extension PersonalHostGateway {
    /// The listener, not the sender, identifies this peer. The Mac browsing
    /// grant and the standalone Node library grant remain independent.
    func handoff(_ read: AgentHandoffRead, from peer: PersonalHostPeer) async throws -> PersonalHostReply {
        func authorize() throws -> Set<UUID> {
            guard serving, let current = config.peers.first(where: { $0.id == peer.id && $0.key == peer.key })
            else { throw LinkFailure("主机已停止共享。") }
            switch read.route {
            case .mcp:
                guard peer.rights.contains(.browse), current.rights.contains(.browse) else { throw LinkFailure() }
            case .node:
                guard peer.readsLibrary == true, current.readsLibrary == true else {
                    throw LinkFailure("主机未开放资料读取权限，或此设备的授权已撤销。")
                }
            }
            return Set(config.peers.filter { $0.rights.contains(.collect) }.map(\.id))
        }
        let devices = try authorize()
        let rows = try await local.agentHandoffs(read.request(), client: read.receiver?.name ?? "",
                                                 limit: read.limit, devices: devices, reader: peer.id)
        guard try authorize() == devices else { throw LinkFailure() }
        try await local.logDeviceAccess("Mac \(peer.id.uuidString.prefix(8)) · 项目交接 · \(rows.count) 条")
        guard try authorize() == devices, AgentHandoff.stillShared(rows) else { throw LinkFailure() }
        return PersonalHostReply(handoffs: rows)
    }

    func remoteHandoffs(_ query: AgentQuery, host: UUID) async throws -> [LinkedItem] {
        guard current, browsing, config.upstream?.id == host, config.upstream?.mcp == true else { throw LinkFailure() }
        let name = query.client.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let receiver = query.plugin ?? AgentHandoff.writers.first { $0.id == name || $0.name.lowercased() == name }
        let read = AgentHandoffRead(route: .mcp, selector: query.query, limit: query.limit, receiver: receiver)
        let reply = try await request(.handoff(read))
        guard browsing, config.upstream?.id == host, config.upstream?.mcp == true else { throw LinkFailure() }
        return try read.checked(reply)
    }
}
