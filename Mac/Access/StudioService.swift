import Foundation

extension StudioGateway {
    private func check(_ device: StudioPeer, _ right: StudioRight) throws {
        guard serving, device.rights.contains(right),
              device.id == config.owner || config.peers.contains(where: { $0.id == device.id && $0.rights.contains(right) })
        else { throw LinkFailure("这台设备未获授权或主机已锁定。") }
    }

    private func allowsUpload(_ peer: StudioPeer, _ grant: KeyPath<StudioPeer, Bool?>) -> Bool {
        serving && peer.rights.contains(.collect) && peer[keyPath: grant] == true &&
            config.peers.contains {
                $0.id == peer.id && $0.key == peer.key && $0.rights.contains(.collect) && $0[keyPath: grant] == true
            }
    }

    func handle(_ call: StudioCall, peer: StudioPeer) async throws -> StudioReply {
        let device = peer.id
        let source = String(device.uuidString.prefix(8))
        switch call {
        case let .library(request):
            // Validate the listener's authenticated device before and after the actor hop.
            func authorize() throws {
                guard serving, config.peers.contains(where: {
                    $0.id == device && $0.key == peer.key && $0.readsLibrary == true
                }) else { throw LinkFailure("主机未开放资料读取权限，或此设备的授权已撤销。") }
            }
            try authorize()
            let result = try await local.readLibrary(request, reader: source)
            try authorize()
            return StudioReply(library: result)
        case .status:
            guard peer.rights.contains(.collect) else { return StudioReply(name: name) }
            let policy = try await local.linkPermissions()
            guard serving, let current = config.peers.first(where: {
                $0.id == device && $0.key == peer.key && $0.rights.contains(.collect)
            }) else { throw LinkFailure() }
            let files = policy["files"] == true
            return StudioReply(name: name,
                               acceptsFiles: files && allowsUpload(peer, \.acceptsFiles),
                               acceptsConnections: files && allowsUpload(peer, \.acceptsConnections) ? true : nil,
                               acceptsClips: policy["browser"] == true && allowsUpload(peer, \.acceptsClips) ? true : nil,
                               readsLibrary: current.readsLibrary == true,
                               acceptsSessions: policy["agents"] == true)
        case let .clip(packet):
            let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
                guard self?.allowsUpload(peer, \.acceptsClips) == true
                else { throw LinkFailure("主机未授权此设备上传浏览器剪藏。") }
            }
            try authorize()
            let receipt = try await local.acceptClip(packet, from: device, authorize: authorize)
            try authorize()
            if receipt.changed { changed() }
            return StudioReply(clipReceipt: receipt)
        case let .connection(packet):
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure("主机未授权此设备上传连接器资料。") }
            let receipt = try await local.acceptConnection(packet, from: device)
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure() }
            guard let receipt else { return StudioReply(removed: true) }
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
        case let .page(scope, term, offset, limit, literalOnly):
            try check(peer, .browse)
            guard (1...24).contains(limit) else { throw LinkFailure("请减少条数。") }
            let page = try await local.phonePage(scope: scope, query: term, limit: limit, offset: offset,
                                                 literalOnly: literalOnly == true)
            try await local.logDeviceAccess("Mac \(source) · \(page.title) · \(page.items.count) 条")
            try check(peer, .browse)
            return StudioReply(items: page.items, oneTimeIDs: page.oneTimeIDs)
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
