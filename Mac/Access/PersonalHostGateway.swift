import Combine
import Foundation
import LocalAuthentication
import SystemConfiguration

struct PersonalHostConfiguration: Codable {
    // Absent in legacy pairings. Unknown versions must fail before a write
    // could silently drop new permissions, key references or replay records.
    enum Format: Int, Codable { case v1 = 1 }
    var formatVersion: Format? = .v1
    var owner = UUID()
    var hosting = false
    var bindAddress: String?
    // Private to the inbox login Keychain. Never returned in a pairing reply.
    var localLibrary: LinkedMac?
    var background = false
    var phoneAdmin = false
    var peers = [PersonalHostPeer]()
    var upstream: PersonalHostPeer?
    var consumed = [UUID: Date]()
}

/// The UI owns one coordinator. Device rights are always resolved on this Mac from
/// the authenticated listener, never from a name or role in a client request.
@MainActor final class PersonalHostGateway: ObservableObject {
    @Published private(set) var config = PersonalHostConfiguration()
    @Published private(set) var joining: ComputerRequest?
    @Published private(set) var pairingName: String?
    @Published private(set) var active = Set<UUID>()
    @Published private(set) var seen = [UUID: Date]()
    @Published var clipStatus = [UUID: PersonalHostClipSync.Result]()
    @Published var issue = ""
    @Published var presenting = false
    @Published var remoteView = false
    @Published private(set) var unlocked = false
    @Published var findFocus = 0
    let client = PersonalHostClient()
    let sourceReceiver = PersonalHostSourceReceiver()
    let local: LocalStore
    let name: String
    var changed: () -> Void = {}
    var refreshSources: () -> Void = {}
    var reviewSearch: ((AgentQuery, PersonalHostPeer) async throws -> [LinkedItem])?
    var resetGrants: () -> Void = {}
    var available: () -> Bool = { true }
    var current: Bool { unlocked && available() }
    var serving: Bool { config.hosting && (current || servingLocked) }
    private var servingLocked = false
    private var indexing: Task<Void, Never>?
    var browsing: Bool { config.upstream?.rights.contains(.browse) == true }
    static var hostname: String {
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0 + ".local" } ?? ""
    }
    private let vault: any PAConfigurationStore
    private var listeners = [UUID: LinkListener]()
    private var localReader: LinkListener?
    private var generation = UUID()
    private var loaded = false
    private var loadedBytes: Data?
    private var pairing: LinkListener?
    private var expiry: Task<Void, Never>?
    private var joinTask: Task<Void, Never>?
    private var authentication: LAContext?
    private var maintenance: Task<Void, Never>?

    init(vault: (any PAConfigurationStore)? = nil, local: LocalStore = .shared, name: String? = nil) {
        self.vault = vault ?? PAKeychain(account: ProcessInfo.processInfo.environment["PERSONOS_HOME"]
            ?? Bundle.main.bundleIdentifier ?? "local", service: "com.personos.local.studio.v1",
            label: String(localized: "PersonOS · 个人主机"))
        self.local = local
        self.name = String((name ?? Host.current().localizedName ?? "Mac").prefix(30))
        client.gateway = self

    }

    func resume() {
        servingLocked = false
        indexing?.cancel()
        indexing = nil
        unlocked = true
        if !loaded {
            do {
                let data = try vault.read()
                if let data { config = try JSONDecoder().decode(PersonalHostConfiguration.self, from: data) }
                loadedBytes = data
                loaded = true
                issue = ""
                remoteView = browsing
            } catch {
                unlocked = false
                issue = String(localized: "未能读取主机配置，请检查应用版本和钥匙串权限。已保留原配对。")
                return
            }
        }
        startServices()
    }

    private func startServices() {
        if serving, maintenance == nil {
            maintenance = Task { [weak self] in
                while !Task.isCancelled {
                    await self?.restoreListeners()
                    let missing = self.map { $0.active.count < $0.config.peers.count } ?? false
                    let bound = self?.config.bindAddress != nil
                    do { try await Task.sleep(for: .seconds(missing ? 2 : bound ? 10 : 45)) } catch { return }
                }
            }
        }
        if current { client.start(config.upstream) }
    }

    private func restoreListeners() async {
        // Preserve the saved private address while offline. The loopback library is independent.
        do { _ = try PersonalHostNetwork.listenerAddress(config.bindAddress) }
        catch {
            if pairing != nil { cancelPairing() }
            for listener in listeners.values { listener.stop() }
            listeners.removeAll()
            active.removeAll()
            issue = PersonalHostNetwork.offline
            return
        }
        if issue == PersonalHostNetwork.offline { issue = "" }
        for peer in config.peers where serving && listeners[peer.id] == nil {
            guard !Task.isCancelled else { return }
            do { try await listen(peer) }
            catch { if serving { issue = String(localized: "无法恢复 \(peer.name) 的连接，将自动重试。") } }
        }
    }

    func lock(stopping: Bool = false, forDevice: Bool = false) {
        servingLocked = !stopping && forDevice && config.background && config.hosting && (unlocked || servingLocked)
        unlocked = false
        presenting = false
        authentication?.invalidate()
        cancelPairing()
        client.stop()
        if !servingLocked {
            stopServing()
        } else if indexing == nil {
            indexing = Task { [weak self] in
                var lastStamp: String?
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: .seconds(90))
                        guard self?.servingLocked == true else { return }
                        let state = try await StoryWorker.call("status")
                        try Task.checkCancellation()
                        let ready = state.status == "ready" ? state : try await StoryWorker.call("sync")
                        try Task.checkCancellation()
                        guard ready.status == "ready", let stamp = ready.stamp, lastStamp != stamp else { continue }
                        // The normal on-device worker owns checkpoints and model selection.
                        // Never delegate background work to another computer.
                        for _ in 0..<8 {
                            try Task.checkCancellation()
                            let result = try await StoryWorker.call("reflect", id: stamp)
                            if result.status == "ready" || result.status == "unavailable" { lastStamp = stamp }
                            if result.status != "partial" { break }
                            try await Task.sleep(for: .seconds(2))
                        }
                    } catch is CancellationError { return }
                    catch {
                        if !Task.isCancelled { self?.issue = String(localized: "后台记忆整理未完成，将自动重试。") }
                    }
                }
            }
        }
    }

    private func stopServing() {
        servingLocked = false
        indexing?.cancel()
        indexing = nil
        generation = UUID()
        localReader?.stop()
        localReader = nil
        maintenance?.cancel()
        maintenance = nil
        for listener in listeners.values { listener.stop() }
        for id in listeners.keys { Task { await sourceReceiver.discard(id) } }
        listeners.removeAll()
        active.removeAll()
    }

    /// Only a standalone inbox starts this listener. Bind explicitly: the name
    /// passed to serve() is descriptive and does not restrict the socket.
    func startLocalLibrary() async throws {
        guard current, serving, config.upstream == nil, localReader == nil else { throw LinkFailure() }
        let listener = try LinkListener(bindAddress: "127.0.0.1")
        let session = generation
        do {
            let link = try await listener.serve(host: "127.0.0.1", name: "PersonOS", limit: 32_768, lifetime: 105) {
                [weak self] (call: PersonalHostCall) -> PersonalHostReply in
                guard let self, self.generation == session, self.current, self.serving else { throw LinkFailure() }
                switch call {
                case .status: return PersonalHostReply(name: self.name)
                case let .library(request):
                    do {
                        let result = try await self.local.readLibrary(request, reader: "local")
                        guard self.generation == session, self.current, self.serving else { throw LinkFailure() }
                        return PersonalHostReply(library: result)
                    } catch let error as LinkFailure { return PersonalHostReply(error: error.reason) }
                    catch { return PersonalHostReply(error: String(localized: "本机未能完成读取，请检查资料库状态。")) }
                default: return PersonalHostReply(error: String(localized: "此连接只用于读取本机资料库。"))
                }
            }
            guard generation == session, current, serving, localReader == nil else { throw LinkFailure() }
            var next = config
            next.localLibrary = link
            try persist(next)
            localReader = listener
        } catch {
            listener.stop()
            throw error
        }
    }

    func authenticate(_ reason: String) async throws {
        guard current, authentication == nil else { throw LinkFailure(String(localized: "请先解锁。")) }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        authentication = context
        defer { context.invalidate(); authentication = nil }
        guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason),
              current, !Task.isCancelled else { throw LinkFailure(String(localized: "未通过验证。")) }
    }

    private func persist(_ next: PersonalHostConfiguration) throws {
        guard loaded else { throw LinkFailure(String(localized: "请先恢复钥匙串访问。")) }
        guard try vault.read() == loadedBytes else { throw LinkFailure(String(localized: "主机配置已更改，请重新打开 PersonOS。")) }
        var updated = next
        updated.formatVersion = .v1
        let data = try JSONEncoder().encode(updated)
        try vault.replace(data)
        loadedBytes = data
        config = updated
    }

    func host(enabled: Bool, background: Bool, phone: Bool, bindAddress: String? = nil) throws {
        guard current, config.upstream == nil, joining == nil else { throw LinkFailure() }
        var next = config
        if enabled { next.bindAddress = try PersonalHostNetwork.listenerAddress(bindAddress) }
        next.hosting = enabled
        next.background = enabled && background
        next.phoneAdmin = enabled && phone
        let restart = !enabled || next.bindAddress != config.bindAddress
        try persist(next)
        cancelPairing()
        if restart { stopServing() }
        startServices()
    }

    func allowClips(from device: UUID, enabled: Bool) throws {
        var next = config
        guard current, config.hosting, let index = next.peers.firstIndex(where: { $0.id == device }),
              next.peers[index].rights.contains(.collect) else { throw LinkFailure() }
        next.peers[index].acceptsClips = enabled
        next.peers[index].acceptsClipRemovals = enabled
        try persist(next)
    }

    func configure(_ peer: PersonalHostPeer) throws {
        guard current, peer.id == config.upstream?.id, peer.key == config.upstream?.key,
              PersonalHostWire.accepts(peer.address), peer.rights == config.upstream?.rights,
              peer.sources.isEmpty || peer.rights.contains(.collect),
              !peer.mcp || peer.rights.contains(.browse) else { throw LinkFailure() }
        try setUpstream(peer)
    }

    private func setUpstream(_ peer: PersonalHostPeer?) throws {
        var next = config
        next.upstream = peer
        try persist(next)
        resetGrants()
        client.stop()
        remoteView = browsing
        startServices()
        refreshSources()
    }

    func disconnect() throws {
        guard current, let upstream = config.upstream else { return }
        try setUpstream(nil)
        Task { _ = try? await upstream.call(.leave) }
    }

    func acceptSources(_ sources: Set<PersonalHostSource>, from peer: PersonalHostPeer) throws {
        guard current, serving, let index = config.peers.firstIndex(where: { $0.id == peer.id && $0.key == peer.key }),
              !peer.rights.isDisjoint(with: PersonalHostRight.allCases) else { throw LinkFailure() }
        var next = config
        next.peers[index].acceptedSources = sources
        try persist(next)
        Task { await sourceReceiver.discard(peer.id) }
    }

    func revoke(_ id: UUID, graceful: Bool = false) throws {
        var next = config
        next.peers.removeAll { $0.id == id }
        try persist(next)
        let listener = listeners.removeValue(forKey: id)
        if graceful { listener?.retire() } else { listener?.stop() }
        active.remove(id)
        seen[id] = nil
        Task { await sourceReceiver.discard(id) }
    }

    func cancelPairing() {
        expiry?.cancel()
        joinTask?.cancel()
        pairing?.stop()
        pairing = nil
        joining = nil
        pairingName = nil
    }

    /// The joining computer initiates every connection, including redeeming its own
    /// one-time request. The trusted phone never receives a standing Mac credential.
    func join(address: String) throws {
        guard current, !config.hosting, config.peers.isEmpty, config.upstream == nil,
              PersonalHostWire.accepts(address) else { throw LinkFailure(String(localized: "请输入主机的 .local 名称、专网 IPv4 或完整的 .ts.net 名称。")) }
        cancelPairing()
        let request = ComputerRequest(id: UUID(), name: name, expires: Date().addingTimeInterval(120),
                                      secret: PersonalHostWire.secret(), port: UInt16.random(in: 49152...65535))
        joining = request
        issue = ""
        joinTask = Task { [weak self] in
            while !Task.isCancelled && Date() < request.expires {
                do {
                    let response = try await PersonalHostWire.call(.join(request.id), address: address,
                                                             port: request.port, key: request.secret)
                    guard let self, self.current, self.joining?.id == request.id, Date() < request.expires,
                          var peer = response.joined, peer.id == request.id, peer.key.count == 32,
                          peer.key != request.secret, peer.port > 1023, !peer.rights.isEmpty else { return }
                    peer.address = address
                    peer.sources = []
                    peer.folderApprovals = nil
                    peer.newSessionsOnly = nil
                    peer.readsLibrary = nil
                    peer.acceptsFiles = nil
                    peer.connectionApprovals = nil
                    peer.acceptsConnections = nil
                    peer.acceptsClips = nil
                    peer.acceptsClipRemovals = nil
                    peer.clipApproval = nil
                    peer.clipScope = nil
                    peer.acceptedSources = nil
                    peer.sourceSelections = nil
                    peer.mcp = false
                    self.joining = nil
                    do { try self.setUpstream(peer) } catch { self.issue = String(localized: "未能保存连接，请在主机移除本设备后重试。") }
                    return
                } catch {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
            if let self, self.joining?.id == request.id {
                self.issue = String(localized: "配对已超时，请检查主机地址并重新生成。")
                self.joining = nil
            }
        }
    }

    func approve(code: String, rights: Set<PersonalHostRight>, viaPhone: Bool = false) async throws {
        let request = try ComputerRequest.parse(code)
        guard current, serving, !viaPhone || config.phoneAdmin, !rights.isEmpty, rights.isSubset(of: PersonalHostRight.allCases),
              config.peers.count < 12, config.consumed[request.id] == nil,
              !config.peers.contains(where: { $0.id == request.id }), pairing == nil
        else { throw LinkFailure(String(localized: "请在已解锁的主机上检查接入权限或等待上次配对结束。")) }
        let temporary = try LinkListener(link: LinkedMac(name: name, host: "127.0.0.1",
                                                       port: request.port, key: request.secret), bindAddress: PersonalHostNetwork.listenerAddress(config.bindAddress))
        pairing = temporary
        pairingName = request.name
        do {
            let bound = try await temporary.startPersonalHost { [weak self, weak temporary] call in
                guard let self, let temporary, self.pairing === temporary, self.current, self.serving,
                      case .join(request.id) = call, request.expires > Date(), self.config.consumed[request.id] == nil
                else { throw LinkFailure(String(localized: "配对已结束。")) }
                var next = self.config
                next.consumed = next.consumed.filter { $0.value > Date() }
                next.consumed[request.id] = request.expires
                try self.persist(next)
                var peer = PersonalHostPeer(id: request.id, name: request.name, port: 0,
                                      key: PersonalHostWire.secret(), rights: rights)
                do {
                    let port = try await self.open(peer)
                    guard self.pairing === temporary, self.current, self.serving, request.expires > Date(),
                          self.listeners[request.id] != nil else { throw LinkFailure() }
                    peer = PersonalHostPeer(id: request.id, name: request.name, port: port, key: peer.key, rights: rights)
                    var state = self.config
                    state.peers.append(peer)
                    try self.persist(state)
                    self.expiry?.cancel()
                    self.pairing = nil
                    self.pairingName = nil
                    temporary.retire()
                    let client = PersonalHostPeer(id: peer.id, name: self.name, port: port, key: peer.key, rights: rights)
                    return PersonalHostReply(joined: client)
                } catch {
                    self.listeners.removeValue(forKey: request.id)?.stop()
                    self.active.remove(request.id)
                    self.issue = String(localized: "未能保存新设备，请重新配对。")
                    throw error
                }
            }
            guard pairing === temporary, bound == request.port else { throw LinkFailure() }
            expiry = Task { [weak self, weak temporary] in
                do { try await Task.sleep(for: .seconds(max(0, request.expires.timeIntervalSinceNow))) } catch { return }
                if let self, self.pairing === temporary { self.cancelPairing() }
            }
        } catch {
            if pairing === temporary { cancelPairing() }
            throw error
        }
    }

    private func listen(_ peer: PersonalHostPeer) async throws {
        let port = try await open(peer)
        guard port == peer.port else { listeners.removeValue(forKey: peer.id)?.stop(); throw LinkFailure() }
    }

    private func open(_ peer: PersonalHostPeer) async throws -> UInt16 {
        let id = peer.id
        let token = generation
        let listener = try LinkListener(link: LinkedMac(name: name, host: "127.0.0.1", port: peer.port, key: peer.key),
                                        bindAddress: PersonalHostNetwork.listenerAddress(config.bindAddress))
        listeners[id] = listener
        listener.failed = { [weak listener, weak self] in
            guard let self, self.listeners[id] === listener else { return }
            self.active.remove(id)
            self.listeners[id] = nil
        }
        do {
            let port = try await listener.startPersonalHost { [weak self, weak listener] call in
                guard let self, self.serving, self.generation == token, self.listeners[id] === listener,
                      let device = self.config.peers.first(where: { $0.id == id }) else { throw LinkFailure() }
                if self.seen[id].map({ $0.timeIntervalSinceNow < -25 }) ?? true { self.seen[id] = Date() }
                if case .leave = call { try self.revoke(id, graceful: true); return PersonalHostReply() }
                let reply = try await self.handle(call, peer: device)
                guard self.serving, self.generation == token, self.listeners[id] === listener else { throw LinkFailure() }
                return reply
            }
            guard serving, token == generation, listeners[id] === listener else { throw LinkFailure() }
            active.insert(id)
            return port
        } catch {
            if listeners[id] === listener { listeners[id] = nil }
            listener.stop()
            throw error
        }
    }
}
