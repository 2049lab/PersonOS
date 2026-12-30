import AppKit
import Combine
#if PERSONOS_SPARKLE
import Sparkle
#endif

@MainActor final class AppUpdates: NSObject, ObservableObject, NSMenuItemValidation {
    static let shared = AppUpdates()
    static let brewCommand = "brew upgrade --cask personos"

    enum Source: Equatable {
        case local, homebrew, unavailable, direct(AppUpdateChannel)
    }

    @Published private(set) var source: Source = .local
    @Published private(set) var automatic = false
    @Published private(set) var canCheck = false
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"

    #if PERSONOS_SPARKLE
    private var updater: SPUUpdater?
    private var observations = Set<AnyCancellable>()
    private var wakeCheck: Task<Void, Never>?
    #endif

    private override init() { super.init() }

    func start() {
        #if PERSONOS_SPARKLE
        guard source == .local, ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil else { return }
        var prefixes = ["/opt/homebrew", "/usr/local"]
        if let prefix = ProcessInfo.processInfo.environment["HOMEBREW_PREFIX"] { prefixes.append(prefix) }
        if AppUpdatePolicy.homebrewManages(Bundle.main.bundleURL, prefixes: prefixes) {
            source = .homebrew
            return
        }
        let info = Bundle.main.infoDictionary ?? [:]
        guard let value = info["PersonOSUpdateChannel"] as? String,
              let channel = AppUpdateChannel(rawValue: value), info["SUFeedURL"] as? String == channel.feed,
              info["SURequireSignedFeed"] as? Bool == true, info["SURequireFeedBundleIdentifier"] as? Bool == true,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true else {
            source = .unavailable
            return
        }
        source = .direct(channel)
        let driver = SPUStandardUserDriver(hostBundle: .main, delegate: nil)
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do { try updater.start() } catch {
            source = .unavailable
            return
        }
        self.updater = updater
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheck = $0 }
            .store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.automatic = $0 }
            .store(in: &observations)
        // Start the first check before Sparkle schedules its next cycle. Sparkle owns the hourly timer.
        if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
        #endif
    }

    func setAutomatic(_ enabled: Bool) {
        #if PERSONOS_SPARKLE
        updater?.automaticallyChecksForUpdates = enabled
        #endif
    }

    func addCheckItem(to menu: NSMenu) {
        guard source != .local else { return }
        let item = NSMenuItem(title: String(localized: "检查更新…"), action: #selector(checkForUpdates), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        canCheck || source == .homebrew || source == .unavailable
    }

    @objc func checkForUpdates() {
        switch source {
        case .local: return
        case .direct:
            #if PERSONOS_SPARKLE
            if let updater, updater.canCheckForUpdates { updater.checkForUpdates() }
            #endif
        case .homebrew, .unavailable:
            let alert = NSAlert()
            alert.messageText = source == .homebrew ? String(localized: "由 Homebrew 管理更新") : String(localized: "无法检查更新")
            alert.informativeText = source == .homebrew
                ? String(localized: "请在终端运行以下命令更新 PersonOS。\n\n") + Self.brewCommand
                : String(localized: "请从 PersonOS 官方发布页重新下载安装包。")
            alert.runModal()
        }
    }

    /// A push is only a hint. Never accept a URL, version or installation instructions from it.
    @discardableResult func checkAfterNotification() -> Bool {
        #if PERSONOS_SPARKLE
        guard let updater, AppUpdatePolicy.shouldCheck(automatic: updater.automaticallyChecksForUpdates,
            busy: updater.sessionInProgress, lastCheck: updater.lastUpdateCheckDate) else { return false }
        updater.checkForUpdatesInBackground()
        return true
        #else
        return false
        #endif
    }

    func didWake() {
        #if PERSONOS_SPARKLE
        guard automatic else { return }
        wakeCheck?.cancel()
        wakeCheck = Task { [weak self] in
            // Give Wi-Fi time to reconnect. Coalesce with scheduled checks and push notifications.
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.checkAfterNotification()
        }
        #endif
    }
}

#if PERSONOS_SPARKLE
extension AppUpdates: SPUUpdaterDelegate {
    // The signed bundle selects the feed, even if an old defaults domain contains an override.
    func feedURLString(for updater: SPUUpdater) -> String? {
        guard case .direct(let channel) = source else { return nil }
        return channel.feed
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        guard case .direct(let channel) = source else { return [] }
        return [channel.rawValue]
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard case .direct(let channel) = source, item.signingValidationStatus == .succeeded,
              item.installationType == "application", !item.isInformationOnlyUpdate, item.contentLength > 0,
              let url = item.fileURL,
              channel.accepts(currentBuild: build, currentVersion: version, build: item.versionString,
                              version: item.displayVersionString, channel: item.channel, download: url) else {
            throw NSError(domain: "com.personos.local.updates", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(localized: "更新来源、签名或版本不符合当前安装要求。")])
        }
    }

    // Display only release notes embedded in the signed feed.
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }
}
#endif
