import BackgroundTasks
import CryptoKit
import UIKit
import UserNotifications

extension LinkRelay {
    /// Bind local preferences to both relay and channel, never to the APNs device token.
    var pushScope: String {
        Data(SHA256.hash(data: Data((server + "\n" + channel).utf8))).base64EncodedString()
    }
}

@MainActor final class ApprovalPush: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate, ObservableObject {
    enum Registration: Equatable {
        case off, starting, ready, stopping, denied, retry(String)
    }

    @Published private(set) var registration: Registration = .off
    @Published var review: ApprovalNotice?
    @Published private(set) var cloudRegistration: Registration = .off
    @Published var cloudReview: CloudApprovalNotice?
    @Published var responseMessage: String?
    private let cloudWindow = CloudAlertWindow(preferences: .standard)
    private weak var cloudAccount: PersonCloud?
    private var cloudScope: String?
    private var cloudVersion = UUID()
    private var cloudRetryAfter = Date.distantPast
    private var cloudTimeout: Task<Void, Never>?
    private var cloudToken: SHA256.Digest?
    private var relayToken: SHA256.Digest?
    private let consent = PushConsent(preferences: .standard)
    private let notifications = UNUserNotificationCenter.current()
    private let refreshID = "com.galapand.personos.context.approvals"
    private var uploading: Task<Void, Never>?
    private var registering: Task<Void, Never>?
    private var version = UUID()
    private var retryAfter = Date.distantPast
    private var registrationScope: String?
    private var sandbox: Bool {
        Bundle.main.object(forInfoDictionaryKey: "POAPNSEnvironment") as? String != "production"
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        JournalRefresh.register()
        notifications.delegate = self
        notifications.setNotificationCategories([ApprovalNotice.category, CloudApprovalNotice.category])
        BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { [weak self] task in
            guard let refresh = task as? BGAppRefreshTask else { task.setTaskCompleted(success: false); return }
            Task { @MainActor in
                guard let self else { refresh.setTaskCompleted(success: false); return }
                self.run(refresh)
            }
        }
        return true
    }

    func enabled(for mac: LinkedMac) -> Bool {
        guard let scope = mac.relay?.pushScope else { return false }
        return consent.enabled == scope
    }

    private func authorizedMac() -> LinkedMac? {
        guard UIApplication.shared.isProtectedDataAvailable, let mac = try? PairingKey().load(),
              enabled(for: mac) else { return nil }
        return mac
    }

    func reconcile(_ mac: LinkedMac?, retry: Bool = false) async {
        if consent.reconcile(with: mac?.relay?.pushScope) {
            // The old relay cannot inherit a new device's consent.
            stopLocally()
            registration = .off
        }
        guard let mac, let scope = mac.relay?.pushScope else { return }
        if case .starting = registration { return }
        if case .stopping = registration { return }
        guard retry || Date() >= retryAfter else { return }
        if consent.pendingRemoval == scope {
            await disable(mac)
        } else if retry && !enabled(for: mac) {
            await enable(mac)
        } else if enabled(for: mac) {
            let settings = await notifications.notificationSettings()
            guard enabled(for: mac) else { return }
            if settings.authorizationStatus == .denied {
                await disable(mac)
                if registration == .off { registration = .denied }
            } else if registration != .ready || retry {
                beginRegistration(scope)
            }
        }
    }

    func enable(_ mac: LinkedMac) async {
        guard let scope = mac.relay?.pushScope else { return }
        let operation = UUID()
        version = operation
        registration = .starting
        do {
            let allowed = try await notifications.requestAuthorization(options: [.alert, .sound])
            guard operation == version else { return }
            guard allowed else { registration = .denied; return }
            guard let stored = try PairingKey().load(), stored.relay == mac.relay, stored.key == mac.key else {
                registration = .off
                return
            }
            consent.enable(scope)
            beginRegistration(scope)
        } catch { if version == operation { fail("通知授权未完成，请重试。") } }
    }

    private func beginRegistration(_ scope: String) {
        guard scope == consent.enabled else { return }
        registering?.cancel()
        registrationScope = scope
        relayToken = nil
        registration = .starting
        UIApplication.shared.registerForRemoteNotifications()
        registering = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.registration == .starting, self.registrationScope == scope else { return }
            self.fail("没有收到 Apple 的注册回执，请检查网络。")
        }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        guard !token.isEmpty else { return }
        let fingerprint = SHA256.hash(data: token)
        let value = token.map { String(format: "%02x", $0) }.joined()
        uploadCloudToken(value, fingerprint: fingerprint)
        guard let mac = authorizedMac(), let scope = mac.relay?.pushScope,
              registrationScope == scope, relayToken != fingerprint else { return }
        registering?.cancel()
        relayToken = fingerprint
        queue(mac, scope: scope, token: value)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        if cloudRegistration == .starting, cloudTimeout != nil {
            cloudFailed("未能注册 Apple 推送，请检查网络和应用签名。")
        }
        guard registrationScope != nil, registrationScope == consent.enabled, registration == .starting,
              relayToken == nil else { return }
        registering?.cancel()
        fail("未能注册 Apple 推送，请检查网络和应用签名。")
    }

    private func fail(_ message: String) {
        relayToken = nil
        registration = .retry(message)
        retryAfter = .now.addingTimeInterval(45)
    }

    func disable(_ mac: LinkedMac) async {
        guard let scope = mac.relay?.pushScope, enabled(for: mac) || consent.pendingRemoval == scope else { return }
        consent.revoke(scope)
        stopLocally()
        queue(mac, scope: scope, token: nil)
        await uploading?.value
    }

    private func stopLocally() {
        version = UUID()
        registering?.cancel()
        registrationScope = nil
        relayToken = nil
        review = nil
        responseMessage = nil
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: refreshID)
        removeDelivered(category: ApprovalNotice.categoryID)
    }

    // APNs registration is app-wide. Unsubscribe each server separately and
    // never discard the other service's token or active alerts.
    private func removeDelivered(category: String) {
        let cutoff = Date.now
        Task {
            let ids = await notifications.deliveredNotifications().compactMap { row -> String? in
                guard row.request.content.categoryIdentifier == category, row.date <= cutoff else { return nil }
                return row.request.identifier
            }
            if !ids.isEmpty { notifications.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// Serialize token updates so a late registration cannot overwrite its subsequent removal.
    private func queue(_ mac: LinkedMac, scope: String, token: String?) {
        let prior = uploading
        let operation = UUID()
        version = operation
        registration = token == nil ? .stopping : .starting
        uploading = Task {
            await prior?.value
            let current = token == nil ? consent.pendingRemoval : consent.enabled
            guard version == operation, scope == current else { return }
            do {
                try await mac.updatePush(token: token, sandbox: sandbox)
                guard version == operation else { return }
                retryAfter = .distantPast
                if token == nil {
                    consent.forget()
                    registration = .off
                } else {
                    registration = .ready
                    schedule()
                }
            } catch {
                guard version == operation else { return }
                fail(token == nil ? "本机提醒已停用，中继撤销未确认。联网后将重试。" :
                        (error as? LinkFailure)?.reason ?? "中继尚未确认推送，请检查服务配置和网络。")
                schedule()
            }
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        let content = notification.request.content
        if content.categoryIdentifier == CloudApprovalNotice.categoryID {
            guard let cloud = cloudAccount, let notice = cloudNotice(notification),
                  matchesCloud(notice, account: cloud) else { return [] }
            return [.list]
        }
        guard content.categoryIdentifier == ApprovalNotice.categoryID,
              let notice = ApprovalNotice(content.userInfo), notice.channel == authorizedMac()?.relay?.channel else {
            return []
        }
        return [.list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        if CloudApprovalNotice.allowsReview(category: content.categoryIdentifier, action: response.actionIdentifier),
           let notice = cloudNotice(response.notification) {
            // Never fetch or decide here. The foreground flow unlocks, checks the
            // account, refreshes the inbox, and matches a single pending request.
            review = nil
            cloudReview = notice
            return
        }
        guard let notice = ApprovalNotice(content.userInfo),
              let action = ApprovalNotice.action(category: content.categoryIdentifier, identifier: response.actionIdentifier),
              let mac = authorizedMac(), notice.channel == mac.relay?.channel else { return }
        switch action {
        case .review:
            cloudReview = nil
            responseMessage = nil
            review = notice
        case .reject:
            do {
                let closed = try await bounded {
                    try await notice.reject(
                        current: {
                            guard let current = self.authorizedMac(), current.key == mac.key,
                                  current.relay == mac.relay else { return nil }
                            return current.relay?.channel
                        },
                        identifiers: { try await mac.requestIDs() },
                        submit: { try await mac.decide(id: $0, allowed: []) })
                }
                responseMessage = closed ? "已拒绝这次申请。" : "这次申请已过期或已在其他设备处理。"
            } catch {
                responseMessage = "未能确认拒绝结果，请打开授权页核对。"
                let alert = UNMutableNotificationContent()
                alert.title = "PersonOS"
                alert.body = "未能确认操作结果，请解锁后查看。"
                try? await center.add(UNNotificationRequest(identifier: "approval-error", content: alert, trigger: nil))
            }
            if review == notice { review = nil }
        }
    }

    /// A background wake can retire obsolete alerts. It never asks for pending excerpts or unlocks the app.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any])
        async -> UIBackgroundFetchResult {
        if let aps = userInfo["aps"] as? [String: Any], let category = aps["category"] as? String,
           category != ApprovalNotice.categoryID { return .noData }
        guard let notice = ApprovalNotice(userInfo), let mac = authorizedMac(),
              mac.relay?.channel == notice.channel else { return .noData }
        return await prune(using: mac)
    }

    func schedule() {
        guard consent.enabled != nil || consent.pendingRemoval != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: refreshID)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        // iOS may deny refresh. Alerts and foreground checks remain independent.
        try? BGTaskScheduler.shared.submit(request)
    }

    private func run(_ refresh: BGAppRefreshTask) {
        schedule()
        let work = Task {
            if UIApplication.shared.isProtectedDataAvailable, let mac = try? PairingKey().load(),
               let pending = consent.pendingRemoval, pending == mac.relay?.pushScope {
                await disable(mac)
                refresh.setTaskCompleted(success: !Task.isCancelled && consent.pendingRemoval == nil)
                return
            }
            guard let mac = authorizedMac() else {
                refresh.setTaskCompleted(success: true)
                return
            }
            let result = await prune(using: mac)
            refresh.setTaskCompleted(success: !Task.isCancelled && result != .failed)
        }
        refresh.expirationHandler = { work.cancel() }
    }

    private func prune(using mac: LinkedMac) async -> UIBackgroundFetchResult {
        guard let channel = mac.relay?.channel else { return .noData }
        let alerts = await notifications.deliveredNotifications().compactMap { row -> (String, UUID)? in
            let data = row.request.content
            guard data.categoryIdentifier == ApprovalNotice.categoryID, let notice = ApprovalNotice(data.userInfo),
                  notice.channel == channel else { return nil }
            return (row.request.identifier, notice.request)
        }
        guard !alerts.isEmpty, !Task.isCancelled else { return .noData }
        do {
            let ids = try await bounded { try await mac.requestIDs() }
            let active = Set(ids.compactMap(UUID.init(uuidString:)))
            guard !Task.isCancelled, authorizedMac()?.relay?.channel == channel else { return .noData }
            let stale = alerts.filter { !active.contains($0.1) }.map(\.0)
            if !stale.isEmpty { notifications.removeDeliveredNotifications(withIdentifiers: stale) }
            return stale.isEmpty ? .noData : .newData
        } catch { return .failed }
    }

    /// Keep a bounded total budget across LAN fallback, relay lookup and the final action.
    private func bounded<T: Sendable>(_ operation: @escaping @MainActor @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { tasks in
            tasks.addTask { try await operation() }
            tasks.addTask {
                try await Task.sleep(for: .seconds(18))
                throw CancellationError()
            }
            defer { tasks.cancelAll() }
            guard let value = try await tasks.next() else { throw CancellationError() }
            return value
        }
    }
}

extension ApprovalPush {
    private func cloudNotice(_ notification: UNNotification) -> CloudApprovalNotice? {
        CloudApprovalNotice(notification.request.content.userInfo, scope: cloudWindow.scope(at: notification.date))
    }

    func matchesCloud(_ notice: CloudApprovalNotice, account cloud: PersonCloud) -> Bool {
        notice.matches(scope: cloud.pushScope, enabled: cloud.pushEnabled)
    }

    /// This is called on unlock and account changes. It never prompts, and
    /// biometric authentication returning the app to active won't re-register.
    func reconcileCloud(_ cloud: PersonCloud, retry: Bool = false) async {
        adopt(cloud)
        guard cloud.active, let scope = cloud.pushScope else { return }
        guard cloudRegistration != .starting, cloudRegistration != .stopping else { return }
        if cloud.pushRemovalPending {
            if retry { await disableCloud(cloud) }
            return
        }
        guard cloud.pushEnabled else { return }
        guard retry || Date() >= cloudRetryAfter else { return }
        let operation = cloudVersion
        let settings = await notifications.notificationSettings()
        guard operation == cloudVersion, cloud.active, scope == cloud.pushScope, cloud.pushEnabled,
              cloudRegistration != .starting, cloudRegistration != .stopping else { return }
        if settings.authorizationStatus == .denied || settings.authorizationStatus == .notDetermined {
            await disableCloud(cloud)
            if scope == cloud.pushScope && cloudRegistration == .off { cloudRegistration = .denied }
        } else if cloudRegistration != .ready || retry {
            beginCloudRegistration()
        }
    }

    func enableCloud(_ cloud: PersonCloud) async {
        adopt(cloud)
        guard cloud.active, let scope = cloud.pushScope, !cloud.pushRemovalPending,
              !cloud.pushEnabled, cloudRegistration != .starting else { return }
        let operation = UUID()
        cloudVersion = operation
        cloudRegistration = .starting
        do {
            let granted = try await notifications.requestAuthorization(options: [.alert, .sound])
            guard operation == cloudVersion else { return }
            guard cloud.active, scope == cloud.pushScope else { cloudRegistration = .off; return }
            guard granted else { cloudRegistration = .denied; return }
            try cloud.enablePush(scope: scope)
            cloudWindow.update(scope)
            beginCloudRegistration()
        } catch {
            if operation == cloudVersion {
                cloudFailed((error as? CloudFailure)?.localizedDescription ?? "通知授权未完成，请重试。")
            }
        }
    }

    func disableCloud(_ cloud: PersonCloud) async {
        guard cloud.active, let scope = cloud.pushScope, cloud.pushEnabled || cloud.pushRemovalPending else { return }
        clearCloudRegistration()
        cloudRegistration = .stopping
        let operation = cloudVersion
        do {
            try await cloud.disablePush(scope: scope)
            if operation == cloudVersion { cloudRegistration = .off }
        } catch {
            if operation == cloudVersion {
                cloudFailed("本机已停止接收云端审批，服务器撤销未确认。联网后会重试。")
            }
        }
    }

    private func adopt(_ cloud: PersonCloud) {
        let scope = cloud.pushScope
        if cloudScope != scope || cloudAccount !== cloud {
            cloudVersion = UUID()
            cloudTimeout?.cancel()
            cloudTimeout = nil
            cloudRetryAfter = .distantPast
            cloudToken = nil
            cloudRegistration = .off
            cloudScope = scope
            cloudAccount = cloud
        }
        if cloudWindow.update(cloud.pushEnabled ? scope : nil) {
            removeDelivered(category: CloudApprovalNotice.categoryID)
            if let notice = cloudReview, !matchesCloud(notice, account: cloud) { cloudReview = nil }
        }
    }

    private func clearCloudRegistration() {
        cloudVersion = UUID()
        cloudTimeout?.cancel()
        cloudTimeout = nil
        cloudToken = nil
        cloudReview = nil
        cloudWindow.update(nil)
        removeDelivered(category: CloudApprovalNotice.categoryID)
    }

    private func beginCloudRegistration() {
        let operation = UUID()
        cloudVersion = operation
        cloudToken = nil
        cloudTimeout?.cancel()
        cloudRegistration = .starting
        cloudTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.cloudVersion == operation else { return }
            self.cloudFailed("没有收到 Apple 的注册回执，请检查网络。")
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    private func cloudFailed(_ message: String) {
        cloudTimeout?.cancel()
        cloudTimeout = nil
        cloudToken = nil
        cloudRegistration = .retry(message)
        cloudRetryAfter = Date().addingTimeInterval(45)
    }

    private func uploadCloudToken(_ value: String, fingerprint: SHA256.Digest) {
        guard let cloud = cloudAccount, let scope = cloudScope, cloud.pushScope == scope, cloud.pushEnabled,
              cloudTimeout != nil || cloudToken != nil, cloudToken != fingerprint else { return }
        cloudTimeout?.cancel()
        cloudTimeout = nil
        guard cloud.active, UIApplication.shared.isProtectedDataAvailable else {
            cloudToken = nil
            cloudRegistration = .off
            return
        }
        let operation = UUID()
        cloudVersion = operation
        cloudToken = fingerprint
        cloudRegistration = .starting
        Task {
            guard cloudVersion == operation else { return }
            do {
                try await cloud.registerPush(token: value, sandbox: sandbox, scope: scope)
                guard cloudVersion == operation, cloud.pushScope == scope, cloud.pushEnabled else { return }
                cloudRetryAfter = .distantPast
                cloudRegistration = .ready
            } catch {
                guard cloudVersion == operation else { return }
                if error is CancellationError || !cloud.active {
                    cloudToken = nil
                    cloudRegistration = .off
                } else {
                    cloudFailed((error as? CloudFailure)?.localizedDescription ?? "云端未确认登记，请联网后重试。")
                }
            }
        }
    }
}
