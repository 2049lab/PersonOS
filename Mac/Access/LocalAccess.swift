import Combine
import Foundation
import LocalAuthentication

/// Both devices operate on one request. Only the owner on this Mac may turn
/// a verified request into a short-lived grant for the exact selected excerpts.
@MainActor final class LocalAccess: ObservableObject {
    private final class Ticket {
        let id: String
        let query: AgentQuery
        let pid: Int32
        let expires: Date
        let identity: AgentIdentity?
        var autoID: String?
        var preview: LinkedRequest?
        var loading = false
        var deciding = false
        var timeout: Task<Void, Never>?
        init(id: String, query: AgentQuery, pid: Int32, lifetime: TimeInterval, identity: AgentIdentity?) {
            self.identity = identity
            self.id = id
            self.query = query
            self.pid = pid
            expires = Date().addingTimeInterval(lifetime)
        }
    }

    typealias Authenticate = @MainActor (LAContext, String) async throws -> Bool
    private let authenticate: Authenticate
    private let vault = AgentVault()
    @Published private(set) var identities = [AgentIdentity]()
    @Published private var permissions = [AgentGrant]()
    var grants: [LinkedGrant] { enabled && sessionActive() ? permissions.filter(\.active).map(\.summary) : [] }
    private let socket = AgentSocket()
    private let local: LocalStore
    private let lifetime: TimeInterval
    private let preferences: UserDefaults
    private var tickets = [Ticket]()
    private var prompt: LAContext?
    private var promptID: String?
    @Published private(set) var enabled: Bool
    @Published private(set) var issue = ""
    @Published private(set) var revision = 0
    @Published private(set) var waitingCount = 0
    let phone = MacPhoneLink()
    var sessionActive: () -> Bool = { false }
    var wake: () -> Void = {}
    var changed: () -> Void = {}
    var saved: () -> Void = {}
    var reportFailure: (String) -> Void = { _ in }
    var first: LinkedRequest? { tickets.first?.preview }
    var process: Int32? { tickets.first?.pid }
    var pending: [LinkedRequest] { tickets.compactMap(\.preview) }

    init(local: LocalStore = .shared, preferences: UserDefaults = .standard, lifetime: TimeInterval = 90,
         authenticate: @escaping Authenticate = { context, reason in
             try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
         }) {
        self.authenticate = authenticate
        self.local = local
        self.preferences = preferences
        self.lifetime = lifetime
        enabled = !preferences.bool(forKey: "personos.agent.disabled")
    }

    func start() {
        do {
            try Library.prepare()
            socket.received = { [weak self] id, query, pid, challenge in self?.receive(id, query, pid, challenge) }
            socket.cancelled = { [weak self] id in
                guard let self, let ticket = self.tickets.first(where: { $0.id == id }) else { return }
                self.finish(ticket, .denied, outcome: "已断开")
            }
            try socket.start(directory: Library.support)
            phone.sessionActive = { [weak self] in self?.sessionActive() == true }
            phone.handle = { [weak self] call in
                guard let self else { throw LinkFailure() }
                return try await self.handle(call)
            }
            phone.resume()
            try vault.load()
            identities = vault.identities
            issue = ""
        } catch { issue = (error as? LinkFailure)?.reason ?? error.localizedDescription }
    }

    func setEnabled(_ value: Bool) {
        preferences.set(!value, forKey: "personos.agent.disabled")
        enabled = value
        if !value { cancelAll() }
    }

    func resume() {
        phone.resume()
        for ticket in tickets { load(ticket) }
    }

    func lock() {
        phone.restrictToJournals()
        cancelAll()
    }

    func stop() {
        phone.suspend()
        cancelAll()
        socket.stop()
    }

    func declineWaiting() {
        for ticket in tickets where ticket.preview == nil {
            finish(ticket, .denied, device: "Mac")
        }
    }

    private func cancelAll() {
        permissions.removeAll()
        prompt?.invalidate()
        prompt = nil
        promptID = nil
        AgentClipboard.clear()
        for ticket in tickets { finish(ticket, .denied, outcome: "已取消") }
    }

    private func receive(_ id: String, _ query: AgentQuery, _ pid: Int32, _ challenge: String?) {
        guard enabled else { socket.answer(id, AgentAnswer(status: .denied)); return }
        guard tickets.count < 5 else { socket.answer(id, AgentAnswer(status: .busy)); return }
        var identity: AgentIdentity?
        if let challenge {
            guard let verified = vault.verify(query, challenge: challenge, pid: pid) else {
                socket.answer(id, AgentAnswer(status: .denied))
                return
            }
            identity = verified
        }
        let ticket = Ticket(id: id, query: query, pid: pid, lifetime: lifetime, identity: identity)
        if let identity, sessionActive() {
            permissions.removeAll { !$0.active }
            ticket.autoID = permissions.first(where: { $0.matches(query, identity: identity) })?.summary.id
        }
        tickets.append(ticket)
        waitingCount = tickets.count
        ticket.timeout = Task { [weak self, weak ticket, lifetime] in
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            if let ticket { self?.finish(ticket, .expired) }
        }
        if ticket.autoID == nil { wake() }
        if sessionActive() { load(ticket) }
    }

    private func load(_ ticket: Ticket) {
        guard ticket.preview == nil, !ticket.loading, sessionActive() else { return }
        ticket.loading = true
        Task {
            let q = ticket.query
            do {
                let items = try await candidates(q)
                guard valid(ticket) else { return }
                let request = LinkedRequest(id: ticket.id, client: q.client, purpose: q.purpose, query: q.query,
                    scope: q.scope, expires: ticket.expires.timeIntervalSince1970, items: items,
                    identity: ticket.identity?.label, limit: q.limit)
                ticket.preview = request
                if let id = ticket.autoID {
                    // Revocation, expiry and record visibility may have changed during lookup.
                    if let grant = permissions.first(where: { $0.summary.id == id }),
                       let selected = try grant.verified(items) {
                        finish(ticket, .approved, items: selected, device: "Mac", outcome: "自动允许", grant: grant.summary)
                        return
                    }
                    permissions.removeAll { $0.summary.id == id }
                    ticket.autoID = nil
                    wake()
                }
                phone.notify(request)
                changed()
            } catch { finish(ticket, .unavailable) }
        }
    }

    private func candidates(_ query: AgentQuery) async throws -> [LinkedItem] {
        guard let scope = ContextScope(rawValue: query.scope) else { throw LinkFailure() }
        return try await local.linkedItems(scope: scope, query: query.query, limit: query.limit)
    }

    private func valid(_ ticket: Ticket) -> Bool {
        guard tickets.contains(where: { $0 === ticket }) else { return false }
        guard ticket.expires > Date() else { finish(ticket, .expired); return false }
        guard enabled, sessionActive(), ticket.identity.map(identities.contains) ?? true else {
            finish(ticket, .denied)
            return false
        }
        return true
    }

    @discardableResult
    private func finish(_ ticket: Ticket, _ status: AgentAnswer.Status, items: [LinkedItem] = [],
                        device: String = "系统", outcome: String? = nil, grant: LinkedGrant? = nil) -> Bool {
        guard let index = tickets.firstIndex(where: { $0 === ticket }) else { return false }
        tickets.remove(at: index)
        waitingCount = tickets.count
        ticket.timeout?.cancel()
        if promptID == ticket.id { prompt?.invalidate(); prompt = nil; promptID = nil }
        var result = status
        if let preview = ticket.preview {
            let label: String = switch status {
            case .denied: "已拒绝"
            case .approved: "已允许"
            case .expired: "已超时"
            default: "未交付"
            }
            let original = ["all", "note", "web", "file", "audio", "session"].contains(preview.scope)
            let event = LinkedAudit(id: ticket.id, client: ticket.query.client, purpose: ticket.query.purpose,
                query: ticket.query.query, scope: ticket.query.scope, device: device, outcome: outcome ?? label,
                created: Date().timeIntervalSince1970, titles: items.map(\.displayTitle),
                candidates: preview.items.count, characters: items.reduce(0) { $0 + $1.text.count },
                canReview: original && !items.isEmpty, identity: ticket.identity?.label,
                grantID: grant?.id, expires: grant?.expires)
            do {
                try AccessHistory.record(event, items: items)
                revision += 1
                issue = ""
            } catch {
                issue = "授权记录写入失败，已停止交付。"
                reportFailure(issue)
                result = .unavailable
            }
        }
        // A contended audit database can delay delivery across an expiry.
        if result == .approved {
            if ticket.expires <= Date() { result = .expired }
            else if !enabled || !sessionActive() { result = .denied }
            else if let id = ticket.autoID, !permissions.contains(where: { $0.summary.id == id && $0.active }) {
                result = .expired
            }
        }
        socket.answer(ticket.id, AgentAnswer(status: result, items: result == .approved ? items : []))
        changed()
        return result == status
    }

    private func confirm(_ reason: String, id: String? = nil) async throws {
        guard prompt == nil, sessionActive(), enabled else { throw LinkFailure("请解锁后重试。") }
        let context = LAContext()
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        promptID = id
        prompt = context
        defer {
            if prompt === context { promptID = nil; prompt = nil }
            context.invalidate()
        }
        guard try await authenticate(context, reason), prompt === context, sessionActive(), enabled
            else { throw LinkFailure("未授权。") }
    }

    func createIdentity(name: String) async throws -> String {
        try await confirm("创建本机 AI 专用凭据")
        let token = try vault.create(name: name)
        identities = vault.identities
        return token
    }

    func removeIdentity(id: String) throws {
        guard sessionActive() else { throw LinkFailure() }
        AgentClipboard.clear()
        let retired = permissions.filter { $0.owner == id && $0.active }
        permissions.removeAll { $0.owner == id }
        for ticket in tickets where ticket.identity?.id == id {
            finish(ticket, .denied, device: "Mac", outcome: "已取消")
        }
        for grant in retired { logRevocation(grant, device: "Mac") }
        try vault.remove(id: id)
        identities = vault.identities
    }

    func revokeGrant(id: String, device: String = "Mac") throws {
        guard sessionActive(), let index = permissions.firstIndex(where: { $0.summary.id == id }) else {
            throw LinkFailure("授权已结束。")
        }
        let retired = permissions.remove(at: index)
        for ticket in tickets where ticket.autoID == id { finish(ticket, .denied, device: device) }
        logRevocation(retired, device: device)
    }

    private func logRevocation(_ retired: AgentGrant, device: String) {
        let grant = retired.summary
        let event = LinkedAudit(id: UUID().uuidString, client: retired.client, purpose: grant.purpose,
            query: grant.query, scope: grant.scope, device: device, outcome: "已撤销",
            created: Date().timeIntervalSince1970, titles: [], identity: grant.identity, grantID: grant.id)
        do { try AccessHistory.record(event, items: []); revision += 1 }
        catch { issue = "授权已撤销，未能写入撤销记录。"; reportFailure(issue) }
    }

    func respond(id: String, allowed: Set<String>, reportEmpty: Bool = false, duration: Int = 0) async throws {
        if !allowed.isEmpty || reportEmpty {
            guard first?.id == id else { throw LinkFailure("申请已结束。") }
            var reason = reportEmpty ? "告知申请方没有匹配的资料" : "允许本次申请读取选中的 \(allowed.count) 条资料"
            if duration != 0 {
                guard [5, 15].contains(duration), !allowed.isEmpty, let identity = first?.identity,
                      tickets.first?.query.eligibleForGrant == true else { throw LinkFailure("本次申请仅支持单次授权。") }
                reason = "允许 \(identity) 在 \(duration) 分钟内按相同请求重复读取选中的 \(allowed.count) 条摘录"
            }
            try await confirm(reason, id: id)
        }
        try await decide(id: id, allowed: allowed, device: "Mac", reportEmpty: reportEmpty, duration: duration)
    }

    private func decide(id: String, allowed: Set<String>, device: String, reportEmpty: Bool = false,
                        duration: Int = 0) async throws {
        let ended = LinkFailure("申请已过期或已在另一台设备处理。")
        guard let ticket = tickets.first(where: { $0.id == id }), valid(ticket),
              let preview = ticket.preview, !ticket.deciding else { throw ended }
        let selected = preview.items.filter { allowed.contains($0.id) }
        guard selected.count == allowed.count else { throw LinkFailure("选择的资料不在本次申请内。") }
        guard !reportEmpty || preview.items.isEmpty else { throw LinkFailure("本次申请有匹配的资料。") }
        // An earlier concurrent decision may already have granted the same
        // request. A later explicit decision supersedes that permission.
        if let identity = ticket.identity {
            permissions.removeAll { $0.matches(ticket.query, identity: identity) }
        }
        if allowed.isEmpty && !reportEmpty {
            guard finish(ticket, .denied, device: device) else { throw LinkFailure(issue) }
            return
        }
        ticket.deciding = true
        do {
            let generation = phone.generation
            let latest = try await candidates(ticket.query)
            guard valid(ticket) else { throw ended }
            guard device == "Mac" || phone.generation == generation else { throw ended }
            guard reportEmpty ? latest.isEmpty : Set(selected).isSubset(of: Set(latest)) else {
                throw LinkFailure("资料已变化，请重新申请。")
            }
            var grant: AgentGrant?
            if duration != 0 {
                guard device == "Mac", let identity = ticket.identity else { throw LinkFailure() }
                grant = try AgentGrant(identity: identity, query: ticket.query, selected: selected, duration: duration)
            }
            guard finish(ticket, .approved, items: selected, device: device,
                         outcome: reportEmpty ? "已告知无结果" : nil, grant: grant?.summary) else { throw LinkFailure(issue) }
            if let grant, let identity = ticket.identity, sessionActive(), enabled, identities.contains(identity) {
                permissions.removeAll { !$0.active || $0.matches(ticket.query, identity: identity) }
                permissions.append(grant)
                Task { [weak self, id = grant.summary.id] in
                    do { try await Task.sleep(for: .seconds(duration * 60)) } catch { return }
                    self?.permissions.removeAll { $0.summary.id == id }
                }
            }
        } catch {
            if finish(ticket, .unavailable, device: device) {
                reportFailure((error as? LinkFailure)?.reason ?? "未能核对资料，已停止交付。")
            }
            throw error
        }
    }

    private func handle(_ call: LinkCall) async throws -> LinkReply {
        guard sessionActive() || call.action == .journal else { throw LinkFailure() }
        switch call.action {
        case .journal:
            let result = try await local.pairedJournals(change: call.journal, after: call.afterVersion)
            if result.changed && sessionActive() { saved() }
            return LinkReply(journals: result.rows)
        case .history: return LinkReply(history: try await local.auditHistory())
        case .grants: return LinkReply(grants: grants)
        case .revokeGrant:
            guard let id = call.id else { throw LinkFailure() }
            try revokeGrant(id: id, device: "iPhone")
        case .requestIDs: return LinkReply(requestIDs: pending.filter { $0.expires > Date().timeIntervalSince1970 }.map(\.id))
        case .review:
            guard let id = call.id, let position = call.position else { throw LinkFailure() }
            let item = try await local.reviewExcerpt(receipt: id, position: position)
            try await local.logDeviceAccess("iPhone · 核对授权摘录")
            revision += 1
            return LinkReply(items: [item])
        case .tags: return LinkReply(tags: try await local.tagDirectory(visibleOnly: true).map(\.path))
        case .pending: return LinkReply(requests: pending)
        case .list:
            guard let raw = call.scope,
                  let query = call.query, let limit = call.limit, let offset = call.offset else { throw LinkFailure() }
            if call.includeReader == true {
                guard raw == "knowledge", query.isEmpty, offset == 0, (1...50).contains(limit) else {
                    throw LinkFailure()
                }
                let shelf = try await KristalLibrary.read(.init(action: "cards"))
                guard sessionActive(), let count = shelf.count, let json = shelf.cardJSON else { throw LinkFailure() }
                let reply = count == 0 ? LinkReply(items: []) : LinkReply(cardJSON: json)
                // Keep the old paged reader available for libraries too large for a single reply.
                if try JSONEncoder().encode(reply).count <= LinkWire.maxReply {
                    try await local.logDeviceAccess("iPhone · 知识 · \(count) 张")
                    guard sessionActive() else { throw LinkFailure() }
                    revision += 1
                    return reply
                }
            }
            let page = try await local.phonePage(scope: raw, query: query, limit: limit, offset: offset)
            guard sessionActive() else { throw LinkFailure() }
            try await local.logDeviceAccess("iPhone · \(page.title) · \(page.items.count) 条")
            guard sessionActive() else { throw LinkFailure() }
            revision += 1
            return LinkReply(items: page.items)
        case .reportEmpty:
            guard let id = call.id, call.allowed == nil else { throw LinkFailure() }
            try await decide(id: id, allowed: [], device: "iPhone", reportEmpty: true)
        case .decide:
            guard let id = call.id, let ids = call.allowed else { throw LinkFailure() }
            try await decide(id: id, allowed: Set(ids), device: "iPhone")
        case .save:
            guard let raw = call.id, let id = UUID(uuidString: raw), let text = call.text,
                  let created = call.created else { throw LinkFailure() }
            try await local.savePhoneNote(id: id, text: text, created: created)
            if sessionActive() { saved() }
        default: throw LinkFailure()
        }
        return LinkReply()
    }
}
