import Foundation

extension StudioGateway {
    private func check(_ device: StudioPeer, _ right: StudioRight) throws {
        guard serving, device.rights.contains(right),
              device.id == config.owner || config.peers.contains(where: { $0.id == device.id && $0.rights.contains(right) })
        else { throw LinkFailure("这台设备未获授权或主机已锁定。") }
    }

    private func allowsUpload(_ peer: StudioPeer, _ grant: KeyPath<StudioPeer, Bool?>) -> Bool {
        serving && peer.rights.contains(.collect) && peer[keyPath: grant] == true &&
            config.peers.contains { $0.id == peer.id && $0.rights.contains(.collect) && $0[keyPath: grant] == true }
    }

    func handle(_ call: StudioCall, peer: StudioPeer) async throws -> StudioReply {
        let device = peer.id
        let source = String(device.uuidString.prefix(8))
        switch call {
        case .status:
            var acceptsFiles = false
            if allowsUpload(peer, \.acceptsFiles) {
                acceptsFiles = (try? await local.folderImportAllowed()) == true
            }
            return StudioReply(name: name, models: peer.rights.contains(.browse) ? models.choices : [],
                               acceptsFiles: acceptsFiles,
                               acceptsConnections: allowsUpload(peer, \.acceptsConnections) ? true : nil)
        case let .connection(packet):
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure("主机未授权此设备上传连接器资料。") }
            let receipt = try await local.acceptConnection(packet, from: device)
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure() }
            if receipt.changed { changed() }
            return StudioReply(fileReceipt: receipt)
        case let .folder(packet):
            let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
                guard self?.allowsUpload(peer, \.acceptsFiles) == true
                else { throw LinkFailure("主机未授权此设备上传文件。") }
            }
            try authorize()
            let receipt = try await StudioFolderReceiver.shared.receive(packet, from: device, into: local, authorize: authorize)
            if receipt.changed { changed() }
            return StudioReply(fileReceipt: receipt)
        case let .upload(packet):
            try check(peer, .collect)
            let receipt = try await local.ingest(packet, from: device)
            if receipt.changed { changed() }
            return StudioReply(receipt: receipt)
        case let .page(scope, term, offset, limit):
            try check(peer, .browse)
            guard (1...24).contains(limit) else { throw LinkFailure("请减少条数。") }
            let page = try await local.phonePage(scope: scope, query: term, limit: limit, offset: offset)
            try await local.logDeviceAccess("Mac \(source) · \(page.title) · \(page.items.count) 条")
            try check(peer, .browse)
            return StudioReply(items: page.items)
        case let .ask(model, question, scope, term, offset, references):
            try check(peer, .browse)
            guard references.count <= 4, Set(references).count == references.count,
                  let selected = models.choices.first(where: { $0.id == model }),
                  await local.allowsExternalAnalysis() else { throw LinkFailure("请检查主机模型、分析权限和所选摘录。") }
            func resolveReferences() async throws -> [String] {
                guard !references.isEmpty else { return [] }
                let page = try await local.phonePage(scope: scope, query: term, limit: 24, offset: offset)
                return try references.map { ref in
                    guard let item = page.items.first(where: { $0.studioReference == ref })
                    else { throw LinkFailure("资料内容或权限有变化，请刷新后重选。") }
                    return item.title + "\n" + item.text
                }
            }
            let excerpts = try await resolveReferences()
            try await local.logDeviceAccess("Mac \(source) · 模型 \(selected.name) · \(excerpts.count) 条摘录")
            try check(peer, .browse)
            let answer = try await models.ask(selected, question: question, excerpts: excerpts, caller: device)
            guard try await resolveReferences() == excerpts, await local.allowsExternalAnalysis() else { throw LinkFailure() }
            try check(peer, .browse)
            return StudioReply(answer: answer)
        case let .offer(route, title):
            try check(peer, .provider)
            let model = StudioModel(device: device, computer: peer.name, route: route, name: title)
            return StudioReply(prompt: try await models.offer(model))
        case let .answer(id, route, answer):
            try check(peer, .provider)
            try models.finish(device, id: id, route: route, answer: answer)
            return StudioReply()
        case .join, .leave: throw LinkFailure()
        }
    }

    func request(_ call: StudioCall) async throws -> StudioReply {
        guard current else { throw LinkFailure() }
        let origin = config.upstream?.id
        let reply: StudioReply
        if let upstream = config.upstream {
            reply = try await upstream.call(call)
        } else {
            guard serving else { throw LinkFailure("请先连接个人主机。") }
            let owner = StudioPeer(id: config.owner, name: name, port: 0, key: Data(), rights: [.browse])
            reply = try await handle(call, peer: owner)
        }
        try Task.checkCancellation()
        guard current, config.upstream?.id == origin else { throw LinkFailure() }
        return reply
    }
}
