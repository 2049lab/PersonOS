import Combine
import Foundation
import LocalAuthentication

enum CloudRevocation: Identifiable {
    case session(CloudSession)
    case credential(CloudCredential)
    case grant(CloudGrant)

    var id: String {
        switch self {
        case .session(let item): item.id
        case .credential(let item): item.id
        case .grant(let item): item.id
        }
    }
    var action: String {
        switch self {
        case .session: String(localized: "结束会话")
        case .credential: String(localized: "撤销连接")
        case .grant: String(localized: "撤销授权")
        }
    }

    func apply(to api: CloudAPI) async throws {
        let key = try CloudAPI.identifier(id)
        switch self {
        case .session: try await api.send("/api/auth/sessions/\(key)/end")
        case .credential: try await api.send("/api/auth/credentials/\(key)", method: "DELETE")
        case .grant: try await api.send("/api/grants/\(key)/revoke")
        }
    }
}

/// One instance per unlocked workspace. No cloud record is copied into the local archive.
@MainActor final class PersonCloud: ObservableObject {
    private(set) var paths = [String]()
    @Published private(set) var drafts = [CloudSubmission]()
    @Published private(set) var lastSync: Date?
    @Published private(set) var conflictingDraft: UUID?
    @Published private(set) var records: [CloudRecord] = []
    @Published private(set) var requests: [CloudReadRequest] = []
    @Published private(set) var grants: [CloudGrant] = []
    @Published private(set) var deliveries: [CloudDelivery] = []
    @Published private(set) var sessions: [CloudSession] = []
    @Published private(set) var credentials: [CloudCredential] = []
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var connectionIssue: String?
    @Published private(set) var loaded = false
    @Published private var account: CloudAccount?
    @Published private var pushBinding: CloudPushBinding?
    @Published private(set) var pushStatus: CloudPushStatus?
    private var pushOperation: Task<CloudPushStatus, Error>?
    private var retryRemovalAt = Date.distantPast
    private let keychain = CloudKeychain()
    private(set) var active = false
    private var generation = 0
    private var revision: Int?
    private var poll: Task<Void, Never>?
    private var initialLoad: Task<Void, Never>?
    private var authentication: LAContext?
    private var byID: [String: CloudRecord] = [:]
    #if os(macOS)
    @Published private(set) var approvalPanel: UUID?
    @Published private(set) var selection: ApprovalSelection?
    #endif
    var pending: CloudReadRequest? { requests.first }
    var pendingChanged: ((CloudReadRequest?) -> Void)?
    var signedIn: Bool { account != nil }
    // Preserve access to existing installations and credential recovery without advertising a hosted service.
    var offersHostedLibrary: Bool {
        signedIn || message != nil || Bundle.main.object(forInfoDictionaryKey: "PersonOSEnableHostedLibrary") as? Bool == true
    }
    var username: String { account?.username ?? "" }
    var server: String { account?.server ?? "" }
    var enrolled: Bool { account?.device != nil }
    var errorMessage: String? { message ?? connectionIssue }

    init() {
        do { account = try keychain.restore(); restorePush() }
        catch { message = CloudFailure.credentials.localizedDescription }
    }

    func record(_ id: String) -> CloudRecord? { byID[id] }

    func start() {
        guard !active else { return }
        active = true
        restorePush()
        restoreDrafts()
        beginPolling()
    }

    func stop() {
        active = false
        reset()
    }

    private func reset() {
        generation += 1
        initialLoad?.cancel()
        initialLoad = nil
        poll?.cancel()
        poll = nil
        authentication?.invalidate()
        authentication = nil
        #if os(macOS)
        selection = nil
        approvalPanel = nil
        #endif
        busy = false
        loaded = false
        pushStatus = nil
        revision = nil
        byID.removeAll()
        records.removeAll()
        drafts.removeAll()
        conflictingDraft = nil
        lastSync = nil
        paths.removeAll()
        sessions.removeAll()
        credentials.removeAll()
        grants.removeAll()
        deliveries.removeAll()
        replaceRequests([])
        message = nil
        connectionIssue = nil
    }

    private func beginPolling() {
        guard active, account != nil, poll == nil else { return }
        poll = Task { [weak self] in
            while !Task.isCancelled {
                guard self != nil else { return }
                if self?.busy == false {
                    await self?.refresh()
                    self?.retryPushRemoval()
                }
                let delay = self?.connectionIssue == nil ? 2 : 10
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func replaceRequests(_ list: [CloudReadRequest]) {
        #if os(macOS)
        // A delta can replace a record without changing the pending request at all.
        if let selection, !list.contains(selection.request) ||
            selection.records != selection.request.recordIds.compactMap(record) {
            clearSelection(selection.owner)
        }
        #endif
        guard list != requests else { return }
        let previous = pending
        requests = list
        if previous != pending { pendingChanged?(pending) }
    }

    private func fail(_ error: Error) {
        guard !(error is CancellationError) else { return }
        if case CloudFailure.server(401, _) = error, account != nil {
            let pending = pushBinding != nil
            clearLogin()
            if pending {
                message = String(localized: "云端登录已失效。请重新登录同一账号，完成通知撤销。")
                return
            }
        }
        message = CloudFailure.describe(error)
    }

    private func clearLogin() {
        reset()
        account = nil
        pushBinding = nil
        do { try keychain.persist(nil) }
        catch { message = CloudFailure.credentials.localizedDescription }
    }

    func login(server: String, username: String, password: String, register: Bool) async {
        guard active, account == nil, !busy else { return }
        let current = generation
        busy = true
        message = nil
        defer { if generation == current { busy = false } }
        do {
            let login = try await CloudAPI(server).login(username: username, password: password, register: register)
            do {
                guard current == generation, !Task.isCancelled else { throw CancellationError() }
                try keychain.persist(login)
            } catch {
                try? await CloudAPI(login).send("/api/auth/logout")
                throw error
            }
            account = login
            restorePush()
            restoreDrafts()
            beginPolling()
        } catch {
            if current == generation { fail(error) }
        }
    }

    /// Always forget this device, including when the network is unavailable.
    func logout() async {
        guard let previous = account, !busy else { return }
        let notice = pushBinding
        let prior = pushOperation
        // Forget local credentials immediately, even if the network stalls. Do not revoke
        // the owner credential on the server until its last push request and DELETE finish.
        clearLogin()
        let current = generation
        busy = true
        defer { if current == generation { busy = false } }
        var problems = [String]()
        if let notice {
            _ = await prior?.result
            do {
                try await CloudAPI(previous).unregisterPush(notice)
                try notice.forgetIfCurrent()
            } catch { problems.append(String(localized: "通知撤销未确认。请重新登录同一账号完成撤销。")) }
        }
        do { try await CloudAPI(previous).send("/api/auth/logout") }
        catch CloudFailure.server(401, _) {}
        catch { problems.append(String(localized: "可在其他设备撤销此登录。")) }
        if current == generation, !problems.isEmpty {
            let detail = problems.joined(separator: "\n")
            message = String(localized: "已退出此设备。\(detail)")
        }
    }

    private func install(_ state: CloudState, removed: [String] = [], delta: Bool = false) throws {
        guard let rows = state.records, Set(rows.map(\.id)).count == rows.count,
              Set(state.requests.map(\.id)).count == state.requests.count,
              state.requests.allSatisfy({ Set($0.recordIds).count == $0.recordIds.count }) else {
            throw CloudFailure.malformed
        }
        if !delta { byID.removeAll(keepingCapacity: true) }
        for id in removed { byID[id] = nil }
        for record in rows { byID[record.id] = record }
        if !delta || !removed.isEmpty || !rows.isEmpty {
            paths = CloudTagIndex.collect(byID.values.map { $0.title + "\n" + $0.body })
            records = byID.values.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
        }
        revision = state.revision
        lastSync = Date()
        loaded = true
        deliveries = Array((state.activity ?? []).lazy.filter { $0.action == "delivery" }.prefix(30))
        grants = state.grants.filter { $0.status == "active" }
        replaceRequests(state.requests.filter { $0.status == "pending" && $0.operation == "read" }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) })
    }

    /// Login, foreground activation and the open page can all ask for the first snapshot.
    /// A cold account is opened once. All waiters see the same result for this unlock.
    func refresh(full: Bool = false) async {
        guard active, account != nil, !Task.isCancelled else { return }
        if let initialLoad { return await initialLoad.value }
        guard revision == nil else { return await pull(full: full) }
        let current = generation
        let task = Task { await self.pull(full: true) }
        initialLoad = task
        await task.value
        if current == generation { initialLoad = nil }
    }

    /// Lightweight polls avoid downloading record bodies unless the server revision changed.
    private func pull(full: Bool) async {
        guard active, let account, !Task.isCancelled else { return }
        let current = generation, base = revision
        do {
            let api = try CloudAPI(account)
            if let base, !full {
                let update = try await api.read("/api/state/updates", CloudState.self)
                guard current == generation, base == revision, !Task.isCancelled else { return }
                if update.revision == base {
                    if connectionIssue != nil { connectionIssue = nil; lastSync = Date() }
                    return
                }
                let delta = try await api.read("/api/state/sync", CloudDelta.self, method: "POST",
                                               body: ["afterRevision": base])
                guard current == generation, base == revision, !Task.isCancelled else { return }
                guard delta.mode == "full" || (delta.mode == "delta" && delta.baseRevision == base) else {
                    throw CloudFailure.malformed
                }
                try install(delta.state, removed: delta.removedRecordIds, delta: delta.mode == "delta")
            } else {
                let state = try await api.read("/api/state", CloudState.self)
                guard current == generation, base == revision, !Task.isCancelled else { return }
                try install(state)
            }
            connectionIssue = nil
        } catch {
            guard current == generation, base == revision, !Task.isCancelled else { return }
            switch error {
            case CloudFailure.server(401, _):
                fail(error)
            case CloudFailure.server(403, _), CloudFailure.server(423, _):
                reset()
                connectionIssue = CloudFailure.describe(error)
                beginPollingAfterDelay()
            default: connectionIssue = CloudFailure.describe(error)
            }
        }
    }

    private func beginPollingAfterDelay() {
        poll = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.poll = nil
            self?.beginPolling()
        }
    }

    private func perform(_ action: (CloudAccount, Int) async throws -> Void) async -> Bool {
        guard active, let account, !busy else { return false }
        #if os(macOS)
        if authentication != nil, let selection { clearSelection(selection.owner) }
        #endif
        busy = true
        message = nil
        let current = generation
        defer { if current == generation { busy = false } }
        do {
            if let initialLoad { await initialLoad.value }
            guard current == generation, !Task.isCancelled else { return false }
            try await action(account, current)
            return current == generation
        } catch {
            if current == generation {
                fail(error)
                if case CloudFailure.server(409, _) = error { await refresh(full: true) }
            }
            return false
        }
    }

    var syncStatus: String {
        if connectionIssue != nil { return loaded ? String(localized: "同步暂停 · 显示上次内容") : String(localized: "尚未取得云端资料") }
        if let lastSync {
            let time = lastSync.formatted(date: .omitted, time: .shortened)
            return String(localized: "上次同步 \(time)")
        }
        return String(localized: "正在连接")
    }

    private func restoreDrafts() {
        guard let account, account.userID != nil else { return }
        do { drafts = try SealedLocalFile.drafts(for: account).decode([CloudSubmission].self) ?? [] }
        catch { message = String(localized: "本机离线草稿无法读取。请检查钥匙串和存储空间。") }
    }

    /// Only explicit user action can publish a local draft. Network recovery never sends it.
    func keep(_ draft: CloudDraft, category: String, level: Int, replacing previous: CloudSubmission? = nil) throws {
        try checkDraft(draft, previous: previous)
        guard active, !busy, !draft.title.isEmpty, !draft.text.isEmpty, (0...3).contains(level) else {
            throw CloudFailure.input(String(localized: "请核对标题、正文和密级。"))
        }
        let row = CloudSubmission(draft: draft, category: category, level: level, saved: Date())
        try replaceDrafts([row] + drafts.filter { $0.id != draft.id })
    }

    private func checkDraft(_ draft: CloudDraft, previous: CloudSubmission?) throws {
        guard drafts.first(where: { $0.id == draft.id }) == previous else {
            throw CloudFailure.input(String(localized: "此草稿已变更。请重新打开，或另存副本。"))
        }
    }

    private func replaceDrafts(_ updated: [CloudSubmission]) throws {
        guard let account, active else { throw CloudFailure.cancelled }
        let store = try SealedLocalFile.drafts(for: account)
        // Do not overwrite a damaged store or stale view after another workspace has saved.
        guard (try store.decode([CloudSubmission].self) ?? []) == drafts else {
            throw CloudFailure.input(String(localized: "离线草稿已变更，请重新打开。"))
        }
        try store.save(updated)
        drafts = updated
    }

    func discard(_ draft: CloudSubmission) {
        guard !busy, drafts.contains(draft) else { return }
        do { try replaceDrafts(drafts.filter { $0.id != draft.id }); message = nil }
        catch { message = String(localized: "未能移除此草稿，请重新打开后再试。") }
    }

    func save(_ draft: CloudDraft, category: String, level: Int, replacing previous: CloudSubmission? = nil) async -> Bool {
        await perform { account, current in
            try checkDraft(draft, previous: previous)
            do { _ = try await CloudAPI(account).create(draft, category: category, level: level) }
            catch let failure as CloudFailure {
                if current == generation, case .server(let status, _) = failure, status == 409 || status == 410 {
                    conflictingDraft = draft.id
                    if status == 410 { await refresh(full: true) }
                }
                throw failure
            }
            guard current == generation else { return }
            conflictingDraft = nil
            if drafts.contains(where: { $0.id == draft.id }) {
                do { try replaceDrafts(drafts.filter { $0.id != draft.id }) }
                catch { message = String(localized: "已上传，但未能清除本机草稿。请核对后手动移除。") }
            }
            await refresh()
        }
    }

    func loadAccess() async {
        struct Credentials: Decodable { let credentials: [CloudCredential] }
        struct Sessions: Decodable { let sessions: [CloudSession] }
        guard active, let account else { return }
        let current = generation
        do {
            let api = try CloudAPI(account)
            async let logins = api.read("/api/auth/credentials", Credentials.self)
            async let conversations = api.read("/api/auth/sessions", Sessions.self)
            let (users, activity) = try await (logins, conversations)
            guard current == generation, !Task.isCancelled else { return }
            sessions = activity.sessions.filter { $0.status == "active" }
            credentials = users.credentials.filter {
                $0.id != account.principal && $0.revoked_at == nil && $0.expires_at > Date().timeIntervalSince1970
            }
        } catch {
            if current == generation && !Task.isCancelled { fail(error) }
        }
    }

    func revoke(_ item: CloudRevocation) async {
        _ = await perform { account, current in
            try await item.apply(to: CloudAPI(account))
            guard current == generation else { return }
            await refresh()
            if current == generation { await loadAccess() }
        }
    }

    func enroll(password: String) async -> Bool {
        await perform { account, current in
            var updated = account
            updated.device = try await CloudDevice.enroll(account, password: password)
            guard current == generation else { return }
            try keychain.persist(updated)
            self.account = updated
        }
    }

    #if os(macOS)
    /// One selection across both surfaces. The floating panel takes precedence over a sheet.
    struct ApprovalSelection: Hashable, CustomStringConvertible {
        let owner: UUID
        let request: CloudReadRequest
        let selected: Set<String>
        let records: [CloudRecord]
        // Equality includes the full snapshot. A new gesture always gets a fresh identity,
        // even when the user returns to the same set of records.
        private let nonce = UUID()
        func hash(into hasher: inout Hasher) { hasher.combine(nonce) }
        var description: String { nonce.uuidString }
    }

    func presentApprovalPanel(_ owner: UUID) {
        if let selection, selection.owner != owner { clearSelection(selection.owner) }
        approvalPanel = owner
    }

    func leaveApproval(_ owner: UUID) {
        clearSelection(owner)
        if approvalPanel == owner { approvalPanel = nil }
    }

    func clearSelection(_ owner: UUID) {
        guard selection?.owner == owner else { return }
        authentication?.invalidate()
        authentication = nil
        selection = nil
    }

    func toggle(_ row: CloudRecord, for request: CloudReadRequest, owner: UUID) {
        guard active, signedIn, !busy, approvalPanel == nil || approvalPanel == owner,
              requests.contains(request), request.recordIds.contains(row.id), record(row.id) == row,
              row.level < 2 || enrolled else { return }
        var ids = Set<String>()
        if let selection {
            if selection.owner == owner, selection.request == request { ids = selection.selected }
            clearSelection(selection.owner)
        }
        if !ids.insert(row.id).inserted { ids.remove(row.id) }
        guard !ids.isEmpty else { return }
        selection = ApprovalSelection(owner: owner, request: request, selected: ids,
                                      records: request.recordIds.compactMap(record))
    }

    func approve(_ snapshot: ApprovalSelection, context: LAContext, visible: () -> Bool) async throws {
        @MainActor func validate() throws {
            guard active, signedIn, !Task.isCancelled, visible(), selection == snapshot,
                  requests.contains(snapshot.request),
                  snapshot.records == snapshot.request.recordIds.compactMap(record) else {
                throw CancellationError()
            }
        }
        try validate()
        guard !busy, authentication == nil else { throw CancellationError() }
        // Leave polling, refusal and changes of selection available while awaiting the finger.
        try await authenticate(count: snapshot.selected.count, context: context)
        try validate()
        guard await submit(snapshot.request, selected: snapshot.selected, validate: validate) else {
            throw CloudFailure.cancelled
        }
    }
    #endif

    private func authenticate(count: Int, context: LAContext) async throws {
        authentication = context
        defer {
            #if !os(macOS)
            context.invalidate()
            #endif
            if context === authentication { authentication = nil }
        }
        #if os(macOS)
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        guard context.canEvaluatePolicy(policy, error: nil), context.biometryType == .touchID else {
            throw CloudFailure.cancelled
        }
        #else
        let policy = LAPolicy.deviceOwnerAuthentication
        #endif
        let reason = String(localized: "允许对方一次读取所选的 \(count.formatted()) 条云端资料")
        guard (try? await context.evaluatePolicy(policy, localizedReason: reason)) == true else {
            throw CloudFailure.cancelled
        }
        #if os(macOS)
        guard authentication === context else { throw CancellationError() }
        #endif
    }

    func decide(_ request: CloudReadRequest, selected: Set<String>) async -> Bool {
        #if os(macOS)
        // Granting access on Mac always requires an active embedded Touch ID result.
        guard selected.isEmpty else { return false }
        if let selection, selection.request == request { clearSelection(selection.owner) }
        #endif
        return await submit(request, selected: selected, validate: {})
    }

    private func submit(_ request: CloudReadRequest, selected: Set<String>, validate: () throws -> Void) async -> Bool {
        await perform { account, current in
            @MainActor func ensureCurrent() throws {
                try validate()
                guard generation == current, requests.contains(request),
                      selected.isSubset(of: request.recordIds), !Task.isCancelled else {
                    throw CloudFailure.input(String(localized: "申请已失效，请刷新。"))
                }
            }
            try ensureCurrent()
            let ids = request.recordIds.filter(selected.contains)
            let chosen = ids.compactMap(record)
            guard chosen.count == ids.count else { throw CloudFailure.input(String(localized: "资料已变更，请刷新。")) }
            var proof: [String: String]?
            if !ids.isEmpty {
                let sensitive = chosen.contains { $0.level >= 2 }
                if sensitive && account.device == nil { throw CloudFailure.input(String(localized: "请先在「访问管理」登记此设备。")) }
                #if !os(macOS)
                try await authenticate(count: ids.count, context: LAContext())
                try ensureCurrent()
                #endif
                if sensitive, let device = account.device {
                    proof = try await device.approval(account, request: request, ids: ids)
                }
                try ensureCurrent()
                guard ids.compactMap(record) == chosen else { throw CloudFailure.input(String(localized: "资料已变更，请刷新。")) }
            }
            try await CloudAPI(account).decide(request, ids: ids, proof: proof)
            guard current == generation else { return }
            replaceRequests(requests.filter { $0.id != request.id })
            await refresh()
        }
    }
}

extension PersonCloud {
    var pushScope: String? { account?.pushScope }
    var pushEnabled: Bool {
        guard let account, let pushBinding else { return false }
        return pushBinding.scope == account.pushScope && pushBinding.principal == account.principal
    }
    var pushRemovalPending: Bool { pushBinding != nil && !pushEnabled }

    private func restorePush() {
        retryRemovalAt = .distantPast
        pushBinding = nil
        guard let scope = pushScope else { return }
        do { pushBinding = try CloudPushBinding.load(scope) }
        catch { message = String(localized: "未能读取本机通知设置，请检查可用存储空间。") }
    }

    private func pushAccount(_ scope: String) throws -> CloudAccount {
        guard active, let account, scope == account.pushScope else {
            throw CloudFailure.input(String(localized: "请解锁并核对当前云端账号。"))
        }
        return account
    }

    /// Only the iOS settings action can grant permission, never a token callback.
    func enablePush(scope: String) throws {
        let login = try pushAccount(scope)
        guard !pushEnabled else { return }
        guard !pushRemovalPending, try CloudPushBinding.load(scope) == nil else {
            throw CloudFailure.input(String(localized: "请先完成此设备上次的通知撤销。"))
        }
        let value = CloudPushBinding(scope: scope, principal: login.principal)
        do { try value.save() }
        catch { throw CloudFailure.input(String(localized: "无法保存云端通知设置，请检查设备存储空间。")) }
        pushBinding = value
        pushStatus = nil
    }

    @discardableResult
    func registerPush(token: String, sandbox: Bool, scope: String) async throws -> CloudPushStatus {
        guard pushEnabled, let binding = pushBinding else { throw CloudFailure.input(String(localized: "请先开启云端通知。")) }
        return try await sendPush(scope: scope) { api in
            try await api.registerPush(binding, token: token, sandbox: sandbox)
        }
    }

    @discardableResult
    func refreshPushStatus(scope: String) async throws -> CloudPushStatus {
        let binding = pushBinding
        return try await sendPush(scope: scope) { api in try await api.pushStatus(binding) }
    }

    func disablePush(scope: String) async throws {
        _ = try pushAccount(scope)
        guard var binding = pushBinding else { return }
        binding.principal = nil
        pushBinding = binding
        pushStatus = nil
        retryRemovalAt = Date().addingTimeInterval(45)
        // A failed local update must not block an attempt to revoke the remote subscription.
        let saved = (try? binding.save()) != nil
        let removing = binding
        do {
            _ = try await sendPush(scope: scope) { api in
                try await api.unregisterPush(removing)
                return CloudPushStatus(registered: false, available: false, reason: "disabled")
            }
            guard pushBinding == binding else { return }
            if let current = try CloudPushBinding.load(scope), current.device == binding.device {
                try current.forgetIfCurrent()
            }
            pushBinding = nil
        } catch {
            if !saved { throw CloudFailure.input(String(localized: "无法保存本机设置，云端通知撤销未确认，请重试。")) }
            throw error
        }
    }

    private func retryPushRemoval() {
        guard active, pushRemovalPending, let scope = pushScope, !busy, Date() >= retryRemovalAt else { return }
        retryRemovalAt = Date().addingTimeInterval(45)
        Task { [weak self] in try? await self?.disablePush(scope: scope) }
    }

    /// A delayed token upload must finish before any subsequent removal. Late responses
    /// cannot publish status into another login or an already locked workspace.
    private func sendPush(scope: String, action: @escaping (CloudAPI) async throws -> CloudPushStatus)
        async throws -> CloudPushStatus {
        let login = try pushAccount(scope)
        let current = generation, binding = pushBinding, prior = pushOperation
        let task = Task {
            _ = await prior?.result
            guard current == generation, binding == pushBinding else { throw CancellationError() }
            let result = try await action(CloudAPI(login))
            guard current == generation, binding == pushBinding else { throw CancellationError() }
            return result
        }
        pushOperation = task
        defer { if task == pushOperation { pushOperation = nil } }
        do {
            let result = try await task.value
            guard current == generation, binding == pushBinding else { throw CancellationError() }
            pushStatus = result
            return result
        } catch {
            if current == generation, case CloudFailure.server(401, _) = error { fail(error) }
            throw error
        }
    }
}
