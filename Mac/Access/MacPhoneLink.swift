import Combine
import Foundation
import LocalAuthentication
import Security
import SystemConfiguration

/// Persist only an established relationship. The QR, its listener and all in-flight
/// reads die on lock. An isolated PERSONOS_HOME never opens the owner's Keychain.
@MainActor final class MacPairStore {
    private let isolated = ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil
    private var temporary: LinkedMac?
    private let enabled = "personos.phone.paired"
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.personos.local.phone",
        kSecAttrAccount as String: "paired-phone"
    ]

    var paired: Bool { isolated ? temporary != nil : UserDefaults.standard.bool(forKey: enabled) }

    func read() throws -> LinkedMac? {
        if isolated { return temporary }
        guard paired else { return nil }
        var attributes = query
        attributes[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(attributes as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let link = try? JSONDecoder().decode(LinkedMac.self, from: data),
              link.valid else { throw LinkFailure(String(localized: "无法读取配对信息，请解除后重新配对。")) }
        return link
    }

    func write(_ link: LinkedMac?) throws {
        if isolated { temporary = link; return }
        if let link {
            let attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(link)]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw LinkFailure(String(localized: "无法保存到钥匙串。")) }
            UserDefaults.standard.set(true, forKey: enabled)
        } else {
            UserDefaults.standard.removeObject(forKey: enabled)
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw LinkFailure(String(localized: "已停用连接，但未能移除钥匙串中的配对信息。"))
            }
        }
    }
}

extension LinkCall.Action {
    // The direct health reply contains only a library generation and fragment receipt.
    var allowsLockedSync: Bool { self == .journal || self == .health }
}

@MainActor final class MacPhoneLink: ObservableObject {
    private let store = MacPairStore()
    let relay = RelayHost()
    private var linked: LinkedMac?
    private(set) var photos = PhonePhotoInbox()
    var photoPeer: String? { linked.map { Library.hash($0.key.base64EncodedString()) } }
    func notify(_ request: LinkedRequest) {
        guard sessionActive(), paired else { return }
        relay.notify(id: request.id, expires: request.expires)
    }

    private var invitation: LinkListener?
    private var device: LinkListener?
    private var prompt: LAContext?
    private var activating: UUID?
    private var expiry: Task<Void, Never>?
    private var deadline: Date?
    private(set) var generation = UUID()
    @Published private(set) var paired = false
    @Published private(set) var online = false
    private(set) var lastDirectContact: Date?
    @Published private(set) var busy = false
    @Published private(set) var code: String?
    @Published private(set) var issue = ""
    var sessionActive: () -> Bool = { false }
    var handle: LinkListener.Handler = { _ in throw LinkFailure() }

    private var hostname: String? {
        guard let label = SCDynamicStoreCopyLocalHostName(nil) as String? else { return nil }
        return label + ".local"
    }

    func resume() {
        guard device == nil, !busy else { return }
        paired = store.paired
        guard paired else { return }
        do {
            guard let link = try store.read() else { throw LinkFailure(String(localized: "无法恢复手机配对。")) }
            linked = link
            startRelay(link)
            guard link.host == hostname || (link.host == "127.0.0.1" && ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil) else {
                throw LinkFailure(String(localized: "Mac 主机名已变化，局域网连接需重新配对。"))
            }
            Task {
                guard device == nil, paired, linked?.key == link.key else { return }
                do { _ = try await listen(link: link, host: link.host) }
                catch { if sessionActive(), paired { issue = String(localized: "无法恢复手机连接，请重试。") } }
            }
        } catch { issue = error.localizedDescription }
    }

    /// Invalidate outstanding reads and approvals while preserving paired sync.
    func restrictToSync() {
        generation = UUID()
        photos.clear()
        photos = PhonePhotoInbox()
        activating = nil
        cancelPairing()
        device?.cancelClients()
        relay.stop()
        if let linked { startRelay(linked) }
    }

    func suspend() {
        relay.stop()
        activating = nil
        linked = nil
        cancelPairing()
        disconnectListener()
    }

    func cancelPairing() {
        prompt?.invalidate()
        prompt = nil
        expiry?.cancel()
        expiry = nil
        invitation?.stop()
        invitation = nil
        deadline = nil
        code = nil
        if activating == nil { busy = false }
    }

    func beginPairing() async {
        guard !busy, !paired, code == nil, sessionActive() else { return }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        prompt = context
        busy = true
        issue = ""
        defer {
            context.invalidate()
            if prompt === context { prompt = nil; busy = false }
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                    localizedReason: String(localized: "允许配对的 iPhone 在应用锁定时同步手记文字，并在解锁后浏览资料和审批申请")),
                  prompt === context, sessionActive(), let hostname else { return }
            try await invite(host: hostname)
        } catch {
            if prompt === context {
                cancelPairing()
                issue = (error as? LinkFailure)?.reason ?? String(localized: "未完成配对。")
            }
        }
    }

    /// The authentication UI and the wire protocol have separate lifetimes.
    func invite(host: String) async throws {
        guard sessionActive(), !paired, invitation == nil else { throw LinkFailure() }
        let listener = try LinkListener()
        invitation = listener
        let link = try await listener.start(host: host, name: "PersonOS") { [weak self, weak listener] call in
            guard let self, let listener, self.invitation === listener, call.action == .pair,
                  self.sessionActive(), let deadline = self.deadline, deadline > Date(), self.code != nil else {
                throw LinkFailure(String(localized: "配对码已失效。"))
            }
            self.code = nil
            self.busy = true
            defer { self.busy = false }
            do {
                let saved = try await self.listen(link: nil, host: host)
                guard self.invitation === listener, self.sessionActive(), deadline > Date() else { throw LinkFailure() }
                try self.store.write(saved)
                self.linked = saved
                self.paired = true
                self.expiry?.cancel()
                listener.retire()
                self.invitation = nil
                return LinkReply(link: saved)
            } catch {
                self.disconnectListener()
                listener.retire()
                self.invitation = nil
                self.issue = String(localized: "配对未完成，请重新生成配对码。")
                throw error
            }
        }
        guard invitation === listener, sessionActive() else { throw LinkFailure() }
        code = try link.invitation()
        deadline = Date().addingTimeInterval(120)
        expiry = Task { [weak self, weak listener] in
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            if let listener, self?.invitation === listener { self?.cancelPairing() }
        }
    }

    private func authorize(_ action: LinkCall.Action) throws {
        guard action.allowsLockedSync || sessionActive() else {
            throw LinkFailure(String(localized: "Mac 已锁定，解锁后可浏览其他资料。"))
        }
    }

    private func listen(link: LinkedMac?, host: String) async throws -> LinkedMac {
        let listener = try LinkListener(link: link)
        device = listener
        listener.failed = { [weak self, weak listener] in
            guard let listener, self?.device === listener else { return }
            self?.disconnectListener()
            self?.issue = String(localized: "手机连接已中断。")
        }
        do {
            let saved = try await listener.start(host: host, name: link?.name ?? String(localized: "我的 Mac")) { [weak self, weak listener] call in
                guard let self, let listener, self.device === listener, self.paired else {
                    throw LinkFailure()
                }
                try self.authorize(call.action)
                if call.action == .disconnect {
                    try self.revoke(fromPhone: true)
                    return LinkReply()
                }
                var reply = try await self.handle(call)
                guard self.device === listener, self.paired, call.action.allowsLockedSync || self.sessionActive() else { throw LinkFailure() }
                if call.action == .pending || call.action == .health { self.lastDirectContact = .now }
                if call.action == .pending { reply.relay = self.linked?.relay }
                return reply
            }
            guard device === listener, link != nil || sessionActive() else { throw LinkFailure() }
            issue = ""
            online = true
            return saved
        } catch {
            if device === listener { disconnectListener() }
            throw error
        }
    }

    private func disconnectListener(graceful: Bool = false) {
        generation = UUID()
        photos.clear()
        photos = PhonePhotoInbox()
        if graceful { device?.retire() } else { device?.stop() }
        device = nil
        online = false
        lastDirectContact = nil
    }

    private func startRelay(_ link: LinkedMac) {
        guard let endpoint = link.relay, paired else { return }
        relay.start(RelayClient(endpoint, key: link.key)) { [weak self] call in
            guard !call.directTransfer, let self, self.linked?.relay == endpoint, self.paired else {
                throw LinkFailure()
            }
            try self.authorize(call.action)
            if call.action == .disconnect {
                try self.revoke(fromPhone: true, fromRelay: true)
                return LinkReply()
            }
            let result = try await self.handle(call)
            guard self.linked?.relay == endpoint, self.paired, call.action == .journal || self.sessionActive() else { throw LinkFailure() }
            return result
        }
    }

    func enableRemote(server: String, invitation: String) async throws {
        guard !busy, paired, sessionActive(), var link = linked, link.relay == nil else { throw LinkFailure() }
        busy = true
        let version = generation
        activating = version
        defer { if activating == version { activating = nil; busy = false } }
        let endpoint = try LinkRelay.fresh(server: server)
        let client = RelayClient(endpoint, key: link.key)
        _ = try await client.enroll(invitation)
        do {
            guard version == generation, sessionActive(), paired, linked?.key == link.key, !Task.isCancelled else {
                throw LinkFailure(String(localized: "配对已变化，请重新连接。"))
            }
            link.relay = endpoint
            try store.write(link)
            linked = link
            startRelay(link)
        } catch {
            try? await client.revoke()
            throw error
        }
    }

    func disableRemote() throws {
        guard sessionActive(), var link = linked else { throw LinkFailure() }
        link.relay = nil
        try store.write(link)
        linked = link
        generation = UUID()
        photos.clear()
        photos = PhonePhotoInbox()
        relay.stop(revoke: true)
    }

    func revoke(fromPhone: Bool = false, fromRelay: Bool = false) throws {
        relay.stop(revoke: true, finishing: fromRelay)
        activating = nil
        busy = false
        linked = nil
        disconnectListener(graceful: fromPhone)
        paired = false
        issue = ""
        try store.write(nil)
    }
}
