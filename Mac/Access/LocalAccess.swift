import Combine
import Foundation
import LocalAuthentication

extension AgentCandidates {
    /// Keep normal ranking when it is ready promptly. A slow related-match
    /// lookup need not block a complete page of exact, in-scope originals.
    /// Either way the owner reviews a single immutable selection.
    static func reviewPage(limit: Int, delay: Duration = .seconds(3),
                           ranked: @escaping @Sendable () async throws -> AgentCandidates,
                           literal: @escaping @Sendable () async throws -> [LinkedItem]) async throws -> AgentCandidates {
        try await withThrowingTaskGroup(of: AgentCandidates?.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await ranked() }
            group.addTask {
                try await Task.sleep(for: delay)
                try Task.checkCancellation()
                guard let rows = try? await literal() else { return nil }
                // A partial or empty keyword page cannot attest to the rest.
                return rows.count == limit ? AgentCandidates(items: rows) : nil
            }
            for try await page in group {
                try Task.checkCancellation()
                if let page { return page }
            }
            throw LinkFailure()
        }
    }
}

/// Both devices operate on one request. Only the owner on this Mac may turn
/// a verified request into a short-lived grant for the exact selected excerpts.
@MainActor final class LocalAccess: ObservableObject {
    struct PendingReview: Identifiable {
        let id: String
        let client: String
        let purpose: String
        let expires: Date
        let preview: LinkedRequest?
    }

    private final class Ticket {
        let id: String
        let query: AgentQuery
        let pid: Int32
        let expires: Date
        let identity: AgentIdentity?
        var autoID: String?
        var literalOnly = false
        var signedPlugin: LocalAgent?
        var automaticPlugin: LocalAgent?
        var automatic: Bool { autoID != nil || automaticPlugin != nil }
        var preview: LinkedRequest?
        var previewHost: UUID?
        var pairedReview: Bool { peer != nil || query.operation == NodeReview.operation }
        var peer: PersonalHostPeer?
        var peerAnswer: CheckedContinuation<AgentAnswer, Never>?
        var handoffHost: UUID?
        var references = [String: AgentReference]()
        var phonePreview: LinkedRequest? {
            guard let preview else { return nil }
            let items = preview.items.filter { references[$0.id]?.source == nil }
            if items.count == preview.items.count { return preview }
            guard !items.isEmpty else { return nil }
            return LinkedRequest(id: preview.id, client: preview.client, purpose: preview.purpose,
                                 query: preview.query, scope: preview.scope, expires: preview.expires,
                                 items: items, identity: preview.identity, limit: preview.limit,
                                 signedApplication: preview.signedApplication)
        }
        var oneTimeIDs = Set<String>()
        var loading = false
        var lookup: Task<Void, Never>?
        var authenticating = false
        var deciding = false
        var reviewDeadline: Date { preview.map { Date(timeIntervalSince1970: $0.expires) } ?? expires }
        // Authentication and revalidation may use the reserved delivery time.
        var deadline: Date { automatic || authenticating || deciding ? expires : reviewDeadline }
        var timeout: Task<Void, Never>?
        var reviewTimeout: Task<Void, Never>?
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
    private let ruleStore: (any PAConfigurationStore)?
    private let verifyPlugin: (LocalAgent, Int32, Int32) -> Bool
    @Published private(set) var automaticReads = [LocalAgent: Set<ContextScope>]()
    private var ruleRevision = 0
    @Published private(set) var identities = [AgentIdentity]()
    @Published private var permissions = [AgentGrant]()
    var grants: [LinkedGrant] { enabled && sessionActive() ? permissions.filter(\.active).map(\.summary) : [] }
    private let socket = AgentSocket()
    private let local: LocalStore
    private let lifetime: TimeInterval
    private let reviewDuration: TimeInterval
    private let preferences: UserDefaults
    private var tickets = [Ticket]()
    private var prompt: LAContext?
    private var promptID: String?
    enum ReminderStyle: String, CaseIterable {
        case island, notification
        static let key = "personos.agent.reminder"
    }
    @Published private(set) var reminderStyle: ReminderStyle
    @Published private(set) var enabled: Bool
    @Published private(set) var issue = ""
    @Published private(set) var revision = 0
    @Published private(set) var waitingCount = 0
    let phone = MacPhoneLink()
    lazy var personalHost: PersonalHostGateway = {
        let gateway = PersonalHostGateway(local: local)
        gateway.available = { [weak self] in self?.sessionActive() == true }
        gateway.reviewSearch = { [weak self] query, peer in
            guard let self else { throw LinkFailure() }
            return try await self.reviewPairedSearch(query, peer)
        }
        gateway.resetGrants = { [weak self] in self?.cancelAll() }
        gateway.changed = { [weak self] in self?.saved() }
        return gateway
    }()
    var sessionActive: () -> Bool = { false }
    var wake: () -> Void = {}
    var changed: () -> Void = {}
    var decisionCompleted: (String, Bool) -> Void = { _, _ in }
    var saved: () -> Void = {}
    var reportFailure: (String) -> Void = { _ in }
    // Project the live tickets only while unlocked. Mac review includes originals
    // that must never appear in the paired phone's filtered preview.
    var pendingReviews: [PendingReview] {
        guard enabled, sessionActive() else { return [] }
        let now = Date()
        return tickets.compactMap { ticket in
            guard !ticket.automatic, ticket.reviewDeadline > now else { return nil }
            return PendingReview(id: ticket.id, client: ticket.query.client, purpose: ticket.query.purpose,
                                 expires: ticket.reviewDeadline, preview: ticket.preview)
        }
    }
    var first: LinkedRequest? { enabled && sessionActive() ? tickets.first?.preview : nil }
    func preparingClient(_ id: String) -> String? {
        guard sessionActive(), let ticket = tickets.first, ticket.id == id, ticket.preview == nil,
              !ticket.automatic else { return nil }
        return ticket.query.client
    }
    // The inactive app can indicate a manual request without exposing any of its contents.
    var attention: (id: String, expires: Date)? {
        guard let ticket = tickets.first, !ticket.automatic else { return nil }
        return (ticket.id, ticket.expires)
    }
    var process: Int32? { tickets.first.flatMap { $0.pairedReview ? nil : $0.pid } }
    var pending: [LinkedRequest] { enabled && sessionActive() ? tickets.compactMap(\.phonePreview) : [] }

    init(local: LocalStore = .shared, preferences: UserDefaults = .standard, lifetime: TimeInterval = 90,
         reviewDuration: TimeInterval = 60, ruleStore: (any PAConfigurationStore)? = nil,
         verifyPlugin: @escaping (LocalAgent, Int32, Int32) -> Bool = VerifiedPlugin.matches,
         authenticate: @escaping Authenticate = { context, reason in
             try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
         }) {
        self.verifyPlugin = verifyPlugin
        self.ruleStore = ruleStore ?? (ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
            ? PAKeychain(account: "verified-plugin-rules-v1", service: "com.personos.local.automatic-reads",
                         label: String(localized: "PersonOS · 免确认读取")) : nil)
        self.authenticate = authenticate
        self.local = local
        self.preferences = preferences
        self.lifetime = lifetime
        self.reviewDuration = reviewDuration
        reminderStyle = preferences.string(forKey: ReminderStyle.key).flatMap(ReminderStyle.init(rawValue:)) ?? .island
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
            automaticReads.removeAll()
            if let data = try ruleStore?.read() { automaticReads = try AutomaticReadRules.decode(data) }
            issue = ""
        } catch { issue = (error as? LinkFailure)?.reason ?? error.localizedDescription }
    }

    func setReminderStyle(_ style: ReminderStyle) {
        guard style != reminderStyle else { return }
        preferences.set(style.rawValue, forKey: ReminderStyle.key)
        reminderStyle = style
        changed()
    }

    func setEnabled(_ value: Bool) {
        preferences.set(!value, forKey: "personos.agent.disabled")
        enabled = value
        if !value { cancelAll() }
    }

    func resume() {
        phone.resume()
        if !tickets.isEmpty { objectWillChange.send() }
        for ticket in tickets { load(ticket) }
    }

    func lock(forDevice: Bool = false) {
        personalHost.lock(forDevice: forDevice)
        phone.restrictToSync()
        Task { await MacHealthStore.shared.lock() }
        cancelAll()
    }

    func stop() {
        personalHost.lock(stopping: true)
        phone.suspend()
        cancelAll()
        socket.stop()
    }

    func declineWaiting() {
        for ticket in tickets where ticket.preview == nil {
            finish(ticket, .denied, device: "Mac")
        }
    }

    func declineLockedRequest(id: String) {
        guard let ticket = tickets.first, ticket.id == id, ticket.preview == nil, !ticket.automatic else { return }
        finish(ticket, .denied, device: "Mac")
    }

    private func cancelAll() {
        permissions.removeAll()
        prompt?.invalidate()
        prompt = nil
        promptID = nil
        AgentClipboard.clear()
        for ticket in tickets { finish(ticket, .denied, outcome: "已取消") }
    }

    func automaticScopes(for plugin: LocalAgent) -> Set<ContextScope> { automaticReads[plugin] ?? [] }

    func setAutomaticScopes(_ scopes: Set<ContextScope>, for plugin: LocalAgent) async throws {
        guard sessionActive(), plugin.hasPlugin, !scopes.contains(.all) else { throw LinkFailure(String(localized: "请解锁后重试。")) }
        let previous = automaticScopes(for: plugin)
        guard previous != scopes else { return }
        let version = ruleRevision
        if !scopes.isSubset(of: previous) {
            try await confirm(String(localized: "允许 \(plugin.name) 在所选范围内免确认读取"))
            guard version == ruleRevision else { throw LinkFailure(String(localized: "设置已变化，请重新选择。")) }
        }
        var next = automaticReads
        next[plugin] = scopes.isEmpty ? nil : scopes
        try persistRules(next)
        cancelPlugin(plugin)
    }

    private func persistRules(_ next: [LocalAgent:Set<ContextScope>]) throws {
        if next.isEmpty { try ruleStore?.remove() }
        else { try ruleStore?.replace(AutomaticReadRules.encode(next)) }
        ruleRevision += 1
        automaticReads = next
    }

    func disconnect(_ plugin: LocalAgent) {
        ruleRevision += 1
        if automaticReads[plugin] != nil {
            var next = automaticReads
            next[plugin] = nil
            do { try persistRules(next) }
            catch {
                automaticReads = next
                issue = String(localized: "已暂停免确认读取，未能从钥匙串移除规则。请在重新连接前核对设置。")
                reportFailure(issue)
            }
        }
        cancelPlugin(plugin)
    }

    private func cancelPlugin(_ plugin: LocalAgent) {
        for ticket in tickets where ticket.query.plugin == plugin {
            finish(ticket, .denied, outcome: "已断开")
        }
        for grant in permissions where grant.plugin == plugin { logRevocation(grant, device: "Mac") }
        permissions.removeAll { $0.plugin == plugin }
    }

    // A standalone install need not enable transcript import. Explicit disconnect also
    // stops already-running plugin processes, including after the Mac app restarts.
    private func accepts(_ plugin: LocalAgent?) -> Bool {
        guard enabled else { return false }
        guard let plugin else { return true }
        do {
            let db = try SQL(Library.database, readOnly: true)
            return try db.run("SELECT value FROM policy WHERE key=?", [plugin.key]).first?["value"] != "off"
        } catch { return false }
    }

    private func verifiedApplication(for ticket: Ticket) -> LocalAgent? {
        guard let plugin = ticket.query.plugin,
              socket.verified(ticket.id, plugin: plugin, using: verifyPlugin) else { return nil }
        return plugin
    }

    private func permitsAutomaticRead(_ ticket: Ticket, by plugin: LocalAgent) -> Bool {
        personalHost.config.upstream?.mcp != true && ticket.signedPlugin == plugin &&
            AutomaticReadRules.permits(ticket.query.scope, within: automaticScopes(for: plugin))
    }

    private func receive(_ id: String, _ query: AgentQuery, _ pid: Int32, _ challenge: String?) {
        guard accepts(query.plugin) else { socket.answer(id, AgentAnswer(status: .denied)); return }
        guard tickets.count < 5 else { socket.answer(id, AgentAnswer(status: .busy)); return }
        if query.operation == NodeReview.operation {
            // The local bridge only ever requests shared excerpts with a fresh
            // owner decision. Its label carries no app identity or grant.
            guard personalHost.config.upstream?.mcp != true else {
                socket.answer(id, AgentAnswer(status: .denied))
                return
            }
            enqueue(Ticket(id: id, query: query, pid: pid, lifetime: min(85, lifetime), identity: nil))
            return
        }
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
        if sessionActive() {
            ticket.signedPlugin = verifiedApplication(for: ticket)
            if ticket.autoID == nil, let plugin = ticket.signedPlugin, permitsAutomaticRead(ticket, by: plugin) {
                ticket.automaticPlugin = plugin
            }
        }
        // Revoked or changed grants may fall back to a manual decision on this same
        // literal page. Never add new sources to a previously approved lookup.
        ticket.literalOnly = ticket.automatic
        enqueue(ticket)
    }

    private func reviewPairedSearch(_ query: AgentQuery, _ peer: PersonalHostPeer) async throws -> [LinkedItem] {
        guard enabled, query.valid, tickets.count < 5, !Task.isCancelled,
              personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
        let id = UUID().uuidString
        let answer: AgentAnswer = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // The Node ends its request at 90 seconds. Leave room for the reply.
                let ticket = Ticket(id: id, query: query, pid: 0, lifetime: min(85, lifetime), identity: nil)
                ticket.peer = peer
                ticket.peerAnswer = continuation
                enqueue(ticket)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let ticket = self.tickets.first(where: { $0.id == id }) else { return }
                self.finish(ticket, .denied, outcome: "已取消")
            }
        }
        try Task.checkCancellation()
        guard answer.status == .approved else { throw LinkFailure(String(localized: "申请未获批准或已结束，请勿自动重试。")) }
        return answer.items
    }

    private func pairedCandidates(_ query: AgentQuery) async throws -> AgentCandidates {
        guard let scope = ContextScope(rawValue: query.scope),
              let topic = AgentQuery.hybridTopic(query.query, in: scope),
              personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
        // Only shared originals. Never follow an upstream or include local-only
        // sources, phone metadata, speaker mappings, raw bodies or attachments.
        let page = try await AgentCandidates.reviewPage(limit: query.limit, ranked: { [local] in
            try await local.hybridCandidates(scope: scope, topic: topic, limit: query.limit, sharedOnly: true)
        }, literal: { [local] in
            try await local.originalCandidates(scope: scope, term: topic, limit: query.limit, offset: 0,
                                               phone: false, sharedOnly: true, context: AgentCandidates(), review: true).items
        })
        guard personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
        return page
    }

    private func enqueue(_ ticket: Ticket) {
        tickets.append(ticket)
        waitingCount = tickets.count
        let expires = ticket.expires
        ticket.timeout = Task { [weak self, weak ticket] in
            do { try await Task.sleep(for: .seconds(max(0, expires.timeIntervalSinceNow)), tolerance: .zero) }
            catch { return }
            if let ticket { self?.finish(ticket, .expired) }
        }
        if !ticket.automatic { wake() }
        if sessionActive() { load(ticket) }
    }

    private func load(_ ticket: Ticket) {
        guard ticket.preview == nil, !ticket.loading, sessionActive() else { return }
        ticket.loading = true
        ticket.lookup = Task { [self, ticket] in
            defer { ticket.lookup = nil }
            let q = ticket.query
            do {
                try Task.checkCancellation()
                guard valid(ticket) else { return }
                if let plugin = ticket.automaticPlugin {
                    guard permitsAutomaticRead(ticket, by: plugin) else { finish(ticket, .denied); return }
                }
                if let host = personalHost.config.upstream, host.mcp {
                    ticket.previewHost = host.id
                    if AgentHandoff.reserved(q.query) { ticket.handoffHost = host.id }
                }
                let result: AgentCandidates
                if ticket.pairedReview {
                    result = try await pairedCandidates(q)
                } else {
                    result = try await candidates(q, literalOnly: ticket.literalOnly,
                                                  sharedOnly: ticket.automaticPlugin != nil, handoffHost: ticket.handoffHost,
                                                  manualMac: !ticket.automatic && !ticket.literalOnly)
                }
                let items = result.items
                ticket.references = result.references
                ticket.oneTimeIDs = result.oneTimeIDs
                guard valid(ticket) else { return }
                // The existing stdio client closes after 100 s. Keep the 90 s
                // request cap, but reserve the final 10 s for Touch ID and delivery.
                let reviewEnd = min(Date().addingTimeInterval(reviewDuration),
                                    ticket.expires.addingTimeInterval(-min(10, lifetime / 9)))
                let request = LinkedRequest(id: ticket.id, client: q.client, purpose: q.purpose, query: q.query,
                    scope: q.scope, expires: reviewEnd.timeIntervalSince1970, items: items,
                    identity: ticket.identity?.label, limit: q.limit, signedApplication: ticket.signedPlugin?.name)
                if let plugin = ticket.automaticPlugin {
                    guard accepts(plugin), permitsAutomaticRead(ticket, by: plugin) else {
                        finish(ticket, .denied, outcome: "已取消")
                        return
                    }
                    ticket.preview = request
                    finish(ticket, .approved, items: items, device: "Mac", outcome: "自动允许")
                    return
                }
                if let id = ticket.autoID {
                    // Revocation, expiry and record visibility may have changed during lookup.
                    if let grant = permissions.first(where: { $0.summary.id == id }),
                       let selected = try grant.verified(items),
                       ticket.oneTimeIDs.isDisjoint(with: selected.map(\.id)) {
                        ticket.preview = request
                        finish(ticket, .approved, items: selected, device: "Mac", outcome: "自动允许", grant: grant.summary)
                        return
                    }
                    permissions.removeAll { $0.summary.id == id }
                }
                guard reviewEnd > Date() else {
                    finish(ticket, .expired)
                    reportFailure(String(localized: "查找用时过长，未发送资料。请缩小申请范围后重试。"))
                    return
                }
                // Tickets are reference types. The queue count does not change
                // when a preview is ready or a grant falls back to owner review.
                objectWillChange.send()
                ticket.preview = request
                if ticket.autoID != nil {
                    ticket.autoID = nil
                    wake()
                }
                ticket.reviewTimeout = Task { [weak self = self, weak ticket = ticket] in
                    do { try await Task.sleep(for: .seconds(max(0, reviewEnd.timeIntervalSinceNow)), tolerance: .zero) }
                    catch { return }
                    guard let ticket, !ticket.authenticating, !ticket.deciding else { return }
                    self?.finish(ticket, .expired)
                }
                if let phonePreview = ticket.phonePreview { phone.notify(phonePreview) }
                changed()
            } catch { finish(ticket, .unavailable) }
        }
    }

    func canRepeat(_ id: String, selected: Set<String>) -> Bool {
        guard let ticket = tickets.first(where: { $0.id == id }), ticket.query.eligibleForGrant else { return false }
        guard let preview = ticket.preview else { return false }
        return preview.permitsRepeat(selected, oneTimeIDs: ticket.oneTimeIDs)
    }

    private func candidates(_ query: AgentQuery, literalOnly: Bool, sharedOnly: Bool = false,
                            handoffHost: UUID? = nil, manualMac: Bool = false) async throws -> AgentCandidates {
        guard let scope = ContextScope(rawValue: query.scope) else { throw LinkFailure() }
        if AgentHandoff.reserved(query.query) {
            if let handoffHost {
                return AgentCandidates(items: try await personalHost.remoteHandoffs(query, host: handoffHost))
            }
            guard scope == .session, let request = AgentHandoff(query.query),
                  personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
            let items = try await local.agentHandoffs(request, client: query.client, limit: query.limit)
            guard personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
            return AgentCandidates(items: items)
        }
        if sharedOnly {
            let items = try await local.linkedItems(scope: scope, query: query.query, limit: query.limit, sharedOnly: true)
            return AgentCandidates(items: items)
        }
        if personalHost.config.upstream?.mcp == true {
            let reply = try await personalHost.request(.page(scope: scope.rawValue, term: query.query, offset: 0,
                                                       limit: min(24, query.limit), literalOnly: literalOnly ? true : nil))
            return try AgentCandidates.personalHost(reply, term: query.query, scope: scope)
        }
        if let topic = AgentQuery.hybridTopic(query.query, in: scope) {
            if literalOnly {
                let direct = try await local.linkedOriginals(scope: scope, term: topic, limit: query.limit)
                return AgentCandidates(items: direct)
            }
            let result = try await AgentCandidates.reviewPage(limit: query.limit, ranked: { [local] in
                try await local.hybridCandidates(scope: scope, topic: topic, limit: query.limit, manualMac: manualMac)
            }, literal: { [local] in
                try await local.linkedOriginals(scope: scope, term: topic, limit: query.limit)
            })
            guard personalHost.config.upstream?.mcp != true else { throw LinkFailure() }
            return result
        }
        let items = try await local.linkedItems(scope: scope, query: query.query, limit: query.limit)
        return AgentCandidates(items: items)
    }

    private func valid(_ ticket: Ticket) -> Bool {
        guard tickets.contains(where: { $0 === ticket }) else { return false }
        guard ticket.deadline > Date() else { finish(ticket, .expired); return false }
        guard enabled, sessionActive(), ticket.identity.map(identities.contains) ?? true,
              ticket.peer.map(personalHost.permitsLibrary) ?? true else {
            finish(ticket, .denied)
            return false
        }
        return true
    }

    private func deliveryStatus(_ ticket: Ticket, items: [LinkedItem]) -> AgentAnswer.Status {
        guard accepts(ticket.query.plugin), sessionActive() else { return .denied }
        if let host = ticket.handoffHost {
            guard personalHost.current, personalHost.browsing, personalHost.config.upstream?.mcp == true,
                  personalHost.config.upstream?.id == host else { return .denied }
        } else if AgentHandoff.reserved(ticket.query.query) {
            guard personalHost.config.upstream?.mcp != true, AgentHandoff.stillShared(items) else { return .denied }
        }
        if let plugin = ticket.automaticPlugin {
            guard permitsAutomaticRead(ticket, by: plugin), verifiedApplication(for: ticket) == plugin else { return .denied }
        } else if let id = ticket.autoID, !permissions.contains(where: { $0.summary.id == id && $0.active }) {
            return .expired
        }
        return ticket.expires > Date() ? .approved : .expired
    }

    @discardableResult
    private func finish(_ ticket: Ticket, _ status: AgentAnswer.Status, items: [LinkedItem] = [],
                        device: String = "系统", outcome: String? = nil, grant: LinkedGrant? = nil) -> Bool {
        guard let index = tickets.firstIndex(where: { $0 === ticket }) else { return false }
        tickets.remove(at: index)
        waitingCount = tickets.count
        ticket.timeout?.cancel()
        ticket.reviewTimeout?.cancel()
        ticket.lookup?.cancel()
        if promptID == ticket.id { prompt?.invalidate(); prompt = nil; promptID = nil }
        // A disconnect can reach the main actor before the timeout callback
        // even though the request has already run out of time.
        let ended = Date()
        var result: AgentAnswer.Status = ticket.deadline <= ended ? .expired : status
        func receipt(_ label: String, approved: [LinkedItem] = [], permission: LinkedGrant? = nil) -> LinkedAudit {
            // A request can end before lookup, including while the Mac is locked.
            // Keep the caller and outcome without persisting unseen search terms.
            let preview = ticket.preview
            let original = ["all", "note", "web", "file", "audio", "session"].contains(ticket.query.scope)
            return LinkedAudit(id: ticket.id, client: ticket.query.client, purpose: preview?.purpose ?? "",
                query: preview?.query ?? "", scope: ticket.query.scope, device: device, outcome: label,
                created: ended.timeIntervalSince1970, titles: approved.map { $0.localSourceTitle ?? $0.receiptTitle },
                candidates: preview?.items.count, characters: approved.reduce(0) { $0 + $1.text.count },
                canReview: original && !approved.isEmpty, identity: ticket.identity?.label,
                grantID: permission?.id, expires: permission?.expires, signedApplication: ticket.signedPlugin?.name)
        }
        let event: LinkedAudit = switch result {
        case .denied: receipt(outcome ?? "已拒绝")
        case .approved: receipt(outcome ?? "已允许", approved: items, permission: grant)
        case .expired: receipt("已超时")
        default: receipt("未交付")
        }
        do {
            try AccessHistory.record(event, items: items, references: ticket.references, handoffHost: ticket.handoffHost) {
                guard result == .approved else { return nil }
                result = deliveryStatus(ticket, items: items)
                guard result != .approved else { return nil }
                return receipt(result == .expired ? "已超时" : "未交付")
            }
            revision += 1
            issue = ""
        } catch {
            issue = String(localized: "授权记录写入失败，已停止交付。")
            reportFailure(issue)
            result = .unavailable
        }
        let answer = AgentAnswer(status: result, items: result == .approved ? items : [])
        if let peer = ticket.peerAnswer {
            ticket.peerAnswer = nil
            peer.resume(returning: answer)
        } else {
            socket.answer(ticket.id, answer)
        }
        if result == status, ticket.preview != nil, device == "Mac" || device == "iPhone", outcome != "自动允许",
           result == .approved || result == .denied {
            decisionCompleted(ticket.id, result == .approved)
        }
        changed()
        return result == status
    }

    private func confirm(_ reason: String, id: String? = nil) async throws {
        guard prompt == nil, sessionActive(), enabled else { throw LinkFailure(String(localized: "请解锁后重试。")) }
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
            else { throw LinkFailure(String(localized: "未授权。")) }
    }

    func createIdentity(name: String) async throws -> String {
        try await confirm(String(localized: "创建本机 AI 专用凭据"))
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
            throw LinkFailure(String(localized: "授权已结束。"))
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
        catch { issue = String(localized: "授权已撤销，未能写入撤销记录。"); reportFailure(issue) }
    }

    func respond(id: String, allowed: Set<String>, reportEmpty: Bool = false, duration: Int = 0) async throws {
        guard let ticket = tickets.first, ticket.id == id, !ticket.authenticating,
              !ticket.deciding, valid(ticket) else { throw LinkFailure(String(localized: "申请已结束。")) }
        defer {
            ticket.authenticating = false
            // A cancelled biometric prompt never renews an expired decision.
            if !ticket.deciding { _ = valid(ticket) }
        }
        if !allowed.isEmpty || reportEmpty {
            guard first?.id == id else { throw LinkFailure(String(localized: "申请已结束。")) }
            let client = first?.client ?? ""
            let recipient = first?.identity ?? first?.signedApplication ?? String(localized: "自称「\(client)」的本机应用")
            let count = allowed.count.formatted()
            var reason = reportEmpty
                ? String(localized: "告知\(recipient)没有匹配的资料")
                : String(localized: "仅这一次向\(recipient)发送 \(count) 条摘录")
            if duration != 0 {
                guard let period = RepeatDuration(rawValue: duration), !allowed.isEmpty, let identity = first?.identity,
                      canRepeat(id, selected: allowed) else { throw LinkFailure(String(localized: "本次申请仅支持单次授权。")) }
                reason = String(localized: "允许 \(identity) 在 \(period.title) 内按相同请求重复读取选中的 \(count) 条摘录")
            }
            ticket.authenticating = true
            try await confirm(reason, id: id)
        }
        try await decide(id: id, allowed: allowed, device: "Mac", reportEmpty: reportEmpty, duration: duration)
    }

    private func decide(id: String, allowed: Set<String>, device: String, reportEmpty: Bool = false,
                        duration: Int = 0) async throws {
        let ended = LinkFailure(String(localized: "申请已过期或已在另一台设备处理。"))
        guard let ticket = tickets.first(where: { $0.id == id }), valid(ticket),
              let preview = ticket.preview, !ticket.deciding,
              device == "Mac" || !ticket.authenticating else { throw ended }
        if device != "Mac" {
            guard let phonePreview = ticket.phonePreview,
                  allowed.isSubset(of: phonePreview.items.map(\.id)) else { throw ended }
        }
        let selected = preview.items.filter { allowed.contains($0.id) }
        guard selected.count == allowed.count else { throw LinkFailure(String(localized: "选择的资料不在本次申请内。")) }
        guard !reportEmpty || preview.items.isEmpty else { throw LinkFailure(String(localized: "本次申请有匹配的资料。")) }
        // An earlier concurrent decision may already have granted the same
        // request. A later explicit decision supersedes that permission.
        if let identity = ticket.identity {
            permissions.removeAll { $0.matches(ticket.query, identity: identity) }
        }
        if allowed.isEmpty && !reportEmpty {
            guard finish(ticket, .denied, device: device) else { throw issue.isEmpty ? ended : LinkFailure(issue) }
            return
        }
        ticket.deciding = true
        do {
            let generation = phone.generation
            let q = ticket.query
            let upstream = personalHost.config.upstream
            guard ticket.previewHost == (upstream?.mcp == true ? upstream?.id : nil) else { throw ended }
            let once: Set<String>
            if ticket.pairedReview, selected.isEmpty {
                guard reportEmpty, try await pairedCandidates(q).items.isEmpty else { throw LinkFailure() }
                once = []
            } else if !selected.isEmpty, ticket.previewHost == nil, !AgentHandoff.reserved(q.query),
               let scope = ContextScope(rawValue: q.scope), [.all, .note, .web, .file, .audio, .session].contains(scope) {
                try await local.validateApproval(selected, references: ticket.references, scope: scope,
                                                 query: q.query, client: q.client, sharedOnly: ticket.pairedReview)
                guard personalHost.config.upstream?.mcp != true else { throw ended }
                once = ticket.oneTimeIDs
            } else {
                // Empty reports, upstream pages, derived items and withdrawals
                // need their own authority to confirm what is current.
                let latest = try await candidates(q, literalOnly: ticket.literalOnly || duration != 0,
                                                  handoffHost: ticket.handoffHost,
                                                  manualMac: device == "Mac" && !ticket.literalOnly && duration == 0)
                guard reportEmpty ? latest.items.isEmpty : Set(selected).isSubset(of: Set(latest.items)),
                      selected.allSatisfy({ ticket.references[$0.id] == latest.references[$0.id] }) else {
                    throw LinkFailure(String(localized: "资料已变化，请重新申请。"))
                }
                once = latest.oneTimeIDs
            }
            guard valid(ticket) else { throw ended }
            guard device == "Mac" || phone.generation == generation else { throw ended }
            var grant: AgentGrant?
            if duration != 0 {
                guard device == "Mac", let identity = ticket.identity,
                      once.isDisjoint(with: allowed) else { throw LinkFailure() }
                grant = try AgentGrant(identity: identity, query: ticket.query, selected: selected, duration: duration)
            }
            guard finish(ticket, .approved, items: selected, device: device,
                         outcome: reportEmpty ? "已告知无结果" : nil, grant: grant?.summary) else {
                throw issue.isEmpty ? ended : LinkFailure(issue)
            }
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
                reportFailure((error as? LinkFailure)?.reason ?? String(localized: "未能核对资料，已停止交付。"))
            }
            throw error
        }
    }

    func reviewExcerpt(receipt: String, position: Int, phone: Bool = false) async throws -> LinkedItem {
        guard sessionActive() else { throw LinkFailure() }
        if let proof = try AccessHistory.remoteHandoff(receipt: receipt, position: position, phone: phone) {
            let rows = try await personalHost.remoteHandoffs(proof.query, host: proof.host)
            guard sessionActive(), let item = rows.first(where: { $0.id == proof.id }),
                  try AccessHistory.digest(item) == proof.digest else { throw LinkFailure(String(localized: "交接已变化或已撤回。")) }
            return item
        }
        return try await local.reviewExcerpt(receipt: receipt, position: position, phone: phone)
    }

    private func handle(_ call: LinkCall) async throws -> LinkReply {
        guard sessionActive() || call.action.allowsLockedSync else { throw LinkFailure() }
        switch call.action {
        case .linkComputer:
            guard let raw = call.text, let scopes = call.allowed else { throw LinkFailure() }
            let rights = Set(scopes.compactMap(PersonalHostRight.init(rawValue:)))
            guard rights.count == scopes.count, rights.isSubset(of: PersonalHostRight.allCases) else { throw LinkFailure() }
            try await personalHost.approve(code: raw, rights: rights, viaPhone: true)
        case .journalPhoto:
            guard let request = call.photo, let peer = phone.photoPeer else { throw LinkFailure() }
            let reply = try await phone.photos.receive(request) { photo, bytes in
                try await local.pairedPhoto(photo, bytes: bytes, peer: peer)
            }
            if request.step == .save && sessionActive() { saved() }
            return reply
        case .health:
            return try await MacHealthStore.shared.receive(call.health, peer: phone.generation,
                                                            progress: call.healthProgress, writeOnly: !sessionActive())
        case .journal:
            let result = try await local.pairedJournals(change: call.journal, after: call.afterVersion)
            if result.changed && sessionActive() { saved() }
            return LinkReply(journals: result.rows)
        case .history: return LinkReply(history: try await local.auditHistory(phone: true))
        case .grants: return LinkReply(grants: grants)
        case .revokeGrant:
            guard let id = call.id else { throw LinkFailure() }
            try revokeGrant(id: id, device: "iPhone")
        case .requestIDs: return LinkReply(requestIDs: pending.filter { $0.expires > Date().timeIntervalSince1970 }.map(\.id))
        case .review:
            guard let id = call.id, let position = call.position else { throw LinkFailure() }
            let item = try await reviewExcerpt(receipt: id, position: position, phone: true)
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
