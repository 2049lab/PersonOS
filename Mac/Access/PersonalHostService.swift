import Foundation

extension PersonalHostGateway {
    private func check(_ device: PersonalHostPeer, _ right: PersonalHostRight) throws {
        guard serving, device.rights.contains(right),
              device.id == config.owner || config.peers.contains(where: { $0.id == device.id && $0.rights.contains(right) })
        else { throw LinkFailure(String(localized: "这台设备未获授权或主机已锁定。")) }
    }

    private func allowsUpload(_ peer: PersonalHostPeer, _ grant: KeyPath<PersonalHostPeer, Bool?>) -> Bool {
        serving && peer.rights.contains(.collect) && peer[keyPath: grant] == true &&
            config.peers.contains { $0.id == peer.id && $0.key == peer.key && $0.rights.contains(.collect) && $0[keyPath: grant] == true }
    }

    private func sourceGrants(_ peer: PersonalHostPeer) -> Set<PersonalHostSource> {
        guard serving, let current = config.peers.first(where: { $0.id == peer.id && $0.key == peer.key }),
              !current.rights.isDisjoint(with: PersonalHostRight.allCases) else { return [] }
        return (current.acceptedSources ?? []).intersection(peer.acceptedSources ?? [])
    }

    func permitsLibrary(_ peer: PersonalHostPeer) -> Bool {
        serving && config.peers.contains {
            $0.id == peer.id && $0.key == peer.key && $0.readsLibrary == true
        }
    }

    func handle(_ call: PersonalHostCall, peer: PersonalHostPeer) async throws -> PersonalHostReply {
        let device = peer.id
        let source = String(device.uuidString.prefix(8))
        func deliver(_ page: (title: String, items: [LinkedItem], oneTimeIDs: Set<String>)) async throws -> PersonalHostReply {
            try await local.logDeviceAccess("Mac \(source) · \(page.title) · \(page.items.count) 条")
            try check(peer, .browse)
            return PersonalHostReply(items: page.items, oneTimeIDs: page.oneTimeIDs)
        }
        switch call {
        case let .handoff(read):
            return try await handoff(read, from: peer)
        case let .library(request):
            // Validate the listener's authenticated device before and after the actor hop.
            func authorize() throws {
                guard permitsLibrary(peer) else { throw LinkFailure(String(localized: "主机未开放资料读取权限，或此设备的授权已撤销。")) }
            }
            try authorize()
            // Explicit scope opt-in. Older hosts reject unknown scopes. Ordinary
            // library calls, including original and attachment reads, stay unchanged.
            let result: LibraryResult
            let review: (String, String, Int, AgentContext?)?
            switch request {
            case let .search(scope, term, limit, offset) where scope.hasPrefix("review-v1."):
                guard offset == 0 else { throw LinkFailure() }
                review = (scope, term, limit, nil)
            case let .review(scope, term, limit, context):
                guard scope.hasPrefix("review-v1.") else { throw LinkFailure() }
                review = (scope, term, limit, context)
            default:
                review = nil
            }
            if let (scope, term, limit, context) = review {
                let fields = scope.split(separator: ".", omittingEmptySubsequences: false)
                guard fields.count == 3, (1...20).contains(limit),
                      let agent = ["hermes": "Hermes", "claude": "Claude Code", "codex": "Codex"][String(fields[1])],
                      let kind = ContextScope(rawValue: String(fields[2])),
                      let topic = AgentQuery.hybridTopic(term, in: kind), let reviewSearch
                else { throw LinkFailure(String(localized: "本次仅支持申请一页原文摘录。")) }
                // Only the peer is authenticated. Never grant the declared agent
                // a plugin identity, an automatic rule or a reusable permission.
                let subject = String(topic.prefix(120))
                let query = AgentQuery(client: String(localized: "\(agent) · 配对设备 \(source)"),
                    purpose: String(localized: "在配对设备上查阅「\(subject)」，仅申请本次选中的摘录。"),
                    query: topic, scope: kind.rawValue, limit: limit, operation: context?.operation,
                    contextType: context?.type, intent: context?.intent, maxChars: context?.maxChars, source: context?.source)
                guard query.valid else { throw LinkFailure() }
                result = .page(try await reviewSearch(query, peer))
            } else {
                result = try await local.readLibrary(request, reader: source)
            }
            try authorize()
            return PersonalHostReply(library: result)
        case .status:
            if device == config.owner && peer.key.isEmpty { return PersonalHostReply(name: name) }
            var acceptsFiles = false
            if allowsUpload(peer, \.acceptsFiles) {
                acceptsFiles = (try? await local.folderImportAllowed()) == true
            }
            var clips = false
            if allowsUpload(peer, \.acceptsClips) {
                clips = (try? await local.clipImportAllowed()) == true && allowsUpload(peer, \.acceptsClips)
            }
            let sessions = peer.rights.contains(.collect) ? try? await local.sessionPolicyForStatus() : false
            guard serving, let grant = config.peers.first(where: { $0.id == device && $0.key == peer.key })
            else { throw LinkFailure() }
            return PersonalHostReply(name: name,
                               acceptsSessions: grant.rights.contains(.collect) ? sessions : false,
                               allowsBrowsing: grant.rights.contains(.browse),
                               readsLibrary: grant.readsLibrary == true,
                               acceptsFiles: acceptsFiles,
                               acceptsConnections: allowsUpload(peer, \.acceptsConnections) ? true : nil,
                               acceptsClips: clips ? true : nil,
                               acceptsClipRemovals: clips && allowsUpload(peer, \.acceptsClipRemovals) ? true : nil,
                               acceptedSources: sourceGrants(peer))
        case .clip, .withdrawClip:
            let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
                guard self?.allowsUpload(peer, \.acceptsClips) == true else {
                    throw LinkFailure(String(localized: "主机未授权此设备同步剪藏。"))
                }
                if case .withdrawClip = call, self?.allowsUpload(peer, \.acceptsClipRemovals) != true {
                    throw LinkFailure(String(localized: "主机未授权此设备撤回剪藏。"))
                }
            }
            try authorize()
            let receipt = try await local.receiveClip(call, from: device, authorize: authorize)
            try authorize()
            if receipt.changed { changed() }
            return PersonalHostReply(clipReceipt: receipt)
        case let .source(packet):
            let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
                guard self?.sourceGrants(peer).contains(packet.manifest.source) == true else {
                    throw LinkFailure(String(localized: "主机未授权此设备同步该来源。"))
                }
            }
            try authorize()
            let receipt = try await sourceReceiver.receive(packet, from: device, into: local, authorize: authorize)
            try authorize()
            if receipt.changed { changed() }
            return PersonalHostReply(sourceReceipt: receipt)
        case let .connection(packet):
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure(String(localized: "主机未授权此设备上传连接器资料。")) }
            let receipt = try await local.acceptConnection(packet, from: device)
            guard allowsUpload(peer, \.acceptsConnections) else { throw LinkFailure() }
            if receipt.changed { changed() }
            return PersonalHostReply(fileReceipt: receipt)
        case let .folder(packet):
            let authorize: @MainActor @Sendable () throws -> Void = { [weak self] in
                guard self?.allowsUpload(peer, \.acceptsFiles) == true
                else { throw LinkFailure(String(localized: "主机未授权此设备上传文件。")) }
            }
            try authorize()
            let receipt = try await PersonalHostFolderReceiver.shared.receive(packet, from: device, into: local, authorize: authorize)
            if receipt.changed { changed() }
            return PersonalHostReply(fileReceipt: receipt)
        case let .upload(packet):
            try check(peer, .collect)
            let receipt = try await local.ingest(packet, from: device)
            if receipt.changed { changed() }
            return PersonalHostReply(receipt: receipt)
        case let .context(scope, term, limit, context):
            try check(peer, .browse)
            guard context.valid, (1...20).contains(limit), term.unicodeScalars.count <= 256,
                  !term.utf8.contains(0), !AgentHandoff.reserved(term),
                  let kind = ContextScope(rawValue: scope), let topic = AgentQuery.hybridTopic(term, in: kind)
            else { throw LinkFailure() }
            let page = try await local.hybridCandidates(scope: kind, topic: topic, limit: limit, sharedOnly: true,
                                                        context: context)
                .bounded(to: context.maxChars, topic: topic)
            return try await deliver((kind.title, page.items, page.oneTimeIDs))
        case let .page(scope, term, offset, limit, literalOnly):
            try check(peer, .browse)
            guard (1...24).contains(limit) else { throw LinkFailure(String(localized: "请减少条数。")) }
            let page = try await local.phonePage(scope: scope, query: term, limit: limit, offset: offset,
                                                 literalOnly: literalOnly == true)
            return try await deliver(page)
        case .join, .leave: throw LinkFailure()
        }
    }

    func request(_ call: PersonalHostCall) async throws -> PersonalHostReply {
        guard current else { throw LinkFailure() }
        let origin = config.upstream?.id
        let reply: PersonalHostReply
        if let upstream = config.upstream {
            reply = try await upstream.call(call)
        } else {
            guard serving else { throw LinkFailure(String(localized: "请先连接个人主机。")) }
            let owner = PersonalHostPeer(id: config.owner, name: name, port: 0, key: Data(), rights: [.browse])
            reply = try await handle(call, peer: owner)
        }
        try Task.checkCancellation()
        guard current, config.upstream?.id == origin else { throw LinkFailure() }
        return reply
    }
}
