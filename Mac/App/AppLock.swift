import AppKit
import LocalAuthentication
import Combine
import IOKit

/// Distributed notifications are only hints. Require an affirmative, unlocked hardware console
/// for this login before restoring an existing session. Missing system state fails closed.
enum MacConsole {
    static func isUnlocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionUserIDKey] as? uid_t == getuid(),
              session[kCGSessionOnConsoleKey] as? Bool == true,
              session[kCGSessionLoginDoneKey] as? Bool == true,
              session["CGSSessionScreenIsLocked"] as? Bool != true,
              CGDisplayIsAsleep(CGMainDisplayID()) == 0 else { return false }
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard root != IO_OBJECT_NULL else { return false }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "IOConsoleLocked" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool == false
    }
}

enum FingerprintState: Equatable {
    case ready, needsEnrollment, unavailable, lockedOut

    static func read(_ context: LAContext) -> Self {
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return context.biometryType == .touchID ? .ready : .unavailable
        }
        switch error?.code {
        case LAError.biometryNotEnrolled.rawValue: return .needsEnrollment
        case LAError.biometryLockout.rawValue: return .lockedOut
        default: return .unavailable
        }
    }
}

struct LockPrompt {
    let settingUp: Bool
    let english: Bool

    // macOS supplies the app name, the sentence prefix and punctuation.
    var reason: String {
        if settingUp { return english ? "enable App Lock" : "开启应用锁" }
        return english ? "unlock your library" : "解锁资料库"
    }

    var title: String {
        guard english else { return reason }
        return settingUp ? "Enable App Lock" : "Unlock Library"
    }

    var cancel: String { english ? "Cancel" : "取消" }
}

@MainActor protocol DeviceSecurity {
    func inspect() async -> FingerprintState
    func verify(in window: NSWindow?) async throws -> Bool
    func systemAvailable() async -> Bool
    func verify(using method: AppLock.Method, in window: NSWindow?, prompt: LockPrompt) async throws -> Bool
    func cancel()
}

extension DeviceSecurity {
    // Existing biometric-only devices must not gain a fallback by default.
    func systemAvailable() async -> Bool { false }
    func verify(using method: AppLock.Method, in window: NSWindow?, prompt: LockPrompt) async throws -> Bool {
        guard method == .touchID else { return false }
        return try await verify(in: window)
    }
}

@MainActor final class MacSecurity: DeviceSecurity {
    private var activeContext: LAContext?

    func inspect() async -> FingerprintState {
        let context = LAContext()
        defer { context.invalidate() }
        return FingerprintState.read(context)
    }

    func systemAvailable() async -> Bool {
        let context = LAContext()
        defer { context.invalidate() }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    func verify(in window: NSWindow?) async throws -> Bool {
        try await verify(using: .touchID, in: window, prompt: LockPrompt(settingUp: false, english: false))
    }

    func verify(using method: AppLock.Method, in window: NSWindow?, prompt: LockPrompt) async throws -> Bool {
        guard let host = window?.contentView else { return false }
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.localizedCancelTitle = prompt.cancel
        activeContext = context
        defer {
            context.invalidate()
            if activeContext === context { activeContext = nil }
        }
        if method == .system {
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return false }
            return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: prompt.reason)
        }
        guard FingerprintState.read(context) == .ready else { return false }
        context.localizedFallbackTitle = ""
        // Welcome uses the macOS prompt even for previously bound Touch ID
        // libraries. Keep the biometric-only policy and no password fallback.
        if window is SetupPanel {
            return try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: prompt.reason)
        }
        let panel = TouchIDPrompt(context: context, prompt: prompt)
        panel.present(in: host)
        defer { panel.removeFromSuperview() }
        guard panel.fingerprint.window === window, !panel.fingerprint.bounds.isEmpty else { return false }
        return try await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: prompt.reason)
    }

    func cancel() {
        activeContext?.invalidate()
        activeContext = nil
    }
}

/// No unlock token is persisted. A lock cancels both the prompt and its asynchronous result.
@MainActor final class AppLock: ObservableObject {
    enum Phase { case locked, checking, verifying, waitingForFocus, unlocked }
    enum Method: String { case touchID, system }

    // Library paths and the app's preferences are independent for a second
    // installation. Missing or invalid settings on a populated Mac keep Touch ID.
    private static let preference = "security.unlockMethod." + Library.hash(Library.support.path)
    private static func savedMethod(_ defaults: UserDefaults) -> Any? {
        // An argument passed to the app at launch must not override a stored
        // Touch ID selection. Read the app domain, not the argument domain.
        if defaults === UserDefaults.standard, let bundle = Bundle.main.bundleIdentifier {
            return defaults.persistentDomain(forName: bundle)?[preference]
        }
        return defaults.object(forKey: preference)
    }

    static func isNewLibrary(defaults: UserDefaults = .standard) -> Bool {
        guard savedMethod(defaults) == nil,
              !defaults.bool(forKey: AgentSetupStage.preference),
              defaults.object(forKey: "security.lockAfterIdle") == nil,
              defaults.object(forKey: "security.unlockWithMac") == nil else { return false }
        let stores = [Library.database, Library.imported,
                      Library.kristal.appendingPathComponent("kristal.db"),
                      Library.support.appendingPathComponent("TiMem/sessions/reading.sqlite3")]
        // Empty application directories are created before first launch.
        // Treat a broken symlink or indeterminate access as existing data.
        return stores.allSatisfy { url in
            var info = stat()
            return lstat(url.path, &info) != 0 && errno == ENOENT
        }
    }

    @Published private(set) var phase = Phase.locked
    @Published private(set) var touchID: FingerprintState?
    @Published private(set) var message = ""
    @Published private(set) var requiresSetup: Bool
    @Published private(set) var method: Method
    private var pendingMethod: Method?
    private let defaults: UserDefaults
    let timeout: AutoLock
    var unlocked: Bool { phase == .unlocked && timeout.valid }
    var busy: Bool { phase != .locked && phase != .unlocked }
    private let device: DeviceSecurity
    private var operation: Task<Void, Never>?
    private let now: () -> ContinuousClock.Instant
    private let consoleUnlocked: () -> Bool
    private var authenticatedAt: ContinuousClock.Instant?
    private(set) var suspendedForDevice = false
    weak var presentationWindow: NSWindow?
    var canReveal: () -> Bool = { false }
    var didUnlock: (() -> Void)?

    init(device: DeviceSecurity, firstUse: Bool = false, defaults: UserDefaults = .standard, timeout: AutoLock? = nil,
         now: @escaping () -> ContinuousClock.Instant = { .now },
         consoleUnlocked: @escaping () -> Bool = MacConsole.isUnlocked) {
        self.device = device
        self.defaults = defaults
        let preference = Self.savedMethod(defaults)
        method = (preference as? String).flatMap(Method.init(rawValue:)) ?? .touchID
        requiresSetup = firstUse && preference == nil
        self.timeout = timeout ?? AutoLock(defaults: defaults)
        self.now = now
        self.consoleUnlocked = consoleUnlocked
    }

    private var setupMethod: Method { requiresSetup ? .system : method }

    func setupAuthentication() async -> (method: Method, available: Bool) {
        let choice = setupMethod
        let ready = await available(choice)
        return (choice, ready && choice == setupMethod && !Task.isCancelled)
    }

    func availableMethods() async -> (touchID: Bool, system: Bool) {
        let finger = await device.inspect()
        let system = requiresSetup || method == .system ? await device.systemAvailable() : false
        guard !Task.isCancelled else { return (false, false) }
        return ((requiresSetup || method == .touchID) && finger == .ready,
                (requiresSetup || method == .system) && system)
    }

    private func available(_ choice: Method) async -> Bool {
        if choice == .system { return await device.systemAvailable() }
        let finger = await device.inspect()
        guard !Task.isCancelled else { return false }
        touchID = finger
        return finger == .ready
    }

    /// Revalidate the existing session without rebuilding the workspace or restarting its timer.
    func recheck() {
        guard phase == .unlocked, operation == nil else { return }
        operation = Task {
            _ = await checkSession()
            if !Task.isCancelled { operation = nil }
        }
    }

    func checkSession() async -> Bool {
        guard !Task.isCancelled, phase == .unlocked, timeout.check() else { return false }
        let current = await available(method)
        guard !Task.isCancelled, phase == .unlocked, timeout.check() else { return false }
        guard current else {
            timeout.expired?()
            if phase == .unlocked { lock() }
            return false
        }
        return true
    }

    private var eligibleForReturn: Bool {
        guard let authenticatedAt else { return false }
        return timeout.policy.device.permits(elapsed: authenticatedAt.duration(to: now()))
    }

    func lock(forDevice: Bool = false) {
        // Sleep, screen lock and a session change can all describe the same transition.
        suspendedForDevice = forDevice && (unlocked || suspendedForDevice) && eligibleForReturn
        if !suspendedForDevice { authenticatedAt = nil }
        timeout.stop()
        operation?.cancel()
        operation = nil
        pendingMethod = nil
        device.cancel()
        phase = .locked
        message = ""
    }

    /// The original verification time survives a device cycle, never a manual lock or an app restart.
    /// A successful return does not extend the eight-hour window or restore any AI grants.
    @discardableResult func resumeWithDevice() -> Bool {
        guard phase == .locked, suspendedForDevice else { return false }
        guard eligibleForReturn else { lock(); return false }
        guard operation == nil else { return true }
        operation = Task {
            defer { if !Task.isCancelled { operation = nil } }
            // The display and console can lag a wake notification briefly.
            for _ in 0..<8 {
                guard !Task.isCancelled, suspendedForDevice else { return }
                if consoleUnlocked() { break }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !Task.isCancelled, consoleUnlocked() else { return }
            let current = await available(method)
            guard !Task.isCancelled, phase == .locked, suspendedForDevice, consoleUnlocked() else { return }
            guard current, eligibleForReturn else { lock(); return }
            suspendedForDevice = false
            timeout.start()
            phase = .unlocked
            didUnlock?()
        }
        return true
    }

    func unlock() {
        guard !requiresSetup else { return }
        unlock(using: method, english: defaults.bool(forKey: "personos.welcome.en"))
    }

    func unlock(using choice: Method, english: Bool) {
        guard phase == .locked, requiresSetup || method == choice else { return }
        guard !(presentationWindow is SetupPanel) || choice == setupMethod else { return }
        if suspendedForDevice { lock() }
        phase = .checking
        message = ""
        operation = Task {
            defer {
                if !Task.isCancelled {
                    if phase == .checking || phase == .verifying { phase = .locked }
                    operation = nil
                }
            }
            let current = await available(choice)
            guard !Task.isCancelled else { return }
            guard current, canReveal() else {
                if !current && choice == .system {
                    message = english ? "macOS authentication is unavailable. Try again." : "macOS 系统验证不可用，请重试。"
                }
                return
            }
            phase = .verifying
            let success: Bool
            do {
                let prompt = LockPrompt(settingUp: requiresSetup, english: english)
                success = try await device.verify(using: choice, in: presentationWindow, prompt: prompt)
            } catch {
                guard !Task.isCancelled else { return }
                success = false
                if let error = error as? LAError, [.userCancel, .systemCancel, .appCancel].contains(error.code) {
                    message = english ? "Cancelled. PersonOS is still locked." : "已取消，PersonOS 仍处于锁定状态。"
                }
            }
            guard !Task.isCancelled else { return }
            let latest = await available(choice)
            guard !Task.isCancelled else { return }
            guard latest, success else {
                if message.isEmpty { message = english ? "Verification failed. Try again." : "身份验证未通过，请重试。" }
                return
            }
            // A successful response can precede AppKit activation. The idle deadline
            // already applies, and changing apps or locking still cancels this result.
            authenticatedAt = now()
            pendingMethod = choice
            timeout.start()
            phase = .waitingForFocus
            revealIfActive()
        }
    }

    func revealIfActive() {
        guard phase == .waitingForFocus, let choice = pendingMethod, canReveal(), timeout.check() else { return }
        pendingMethod = nil
        if requiresSetup {
            defaults.set(choice.rawValue, forKey: Self.preference)
            method = choice
            requiresSetup = false
        }
        phase = .unlocked
        didUnlock?()
    }
}
