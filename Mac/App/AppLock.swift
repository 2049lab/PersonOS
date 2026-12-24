import AppKit
import LocalAuthentication
import Combine

enum FileVaultState: Equatable {
    case enabled, disabled, unknown

    static func parse(exit: Int32, output: String) -> Self {
        switch (exit, output.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case (0, "true"): return .enabled
        case (1, "false"): return .disabled
        default: return .unknown
        }
    }

    static func read() -> Self {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/fdesetup")
        process.arguments = ["isactive"]
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return .unknown }
        guard finished.wait(timeout: .now() + 5) == .success else {
            if process.isRunning { process.terminate() }
            return .unknown
        }
        guard process.terminationReason == .exit,
            let data = try? pipe.fileHandleForReading.readToEnd(),
            let output = String(data: data, encoding: .utf8)
        else { return .unknown }
        return parse(exit: process.terminationStatus, output: output)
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

struct SecurityRequirements: Equatable {
    let fileVault: FileVaultState
    let touchID: FingerprintState
    var ready: Bool { fileVault == .enabled && touchID == .ready }
}

@MainActor protocol DeviceSecurity {
    func inspect() async -> SecurityRequirements
    func verify(in window: NSWindow?) async throws -> Bool
    func cancel()
}

@MainActor final class MacSecurity: DeviceSecurity {
    private var prompt: LAContext?

    func inspect() async -> SecurityRequirements {
        let disk = await Task.detached(priority: .userInitiated) { FileVaultState.read() }.value
        return SecurityRequirements(fileVault: disk, touchID: FingerprintState.read(LAContext()))
    }

    func verify(in window: NSWindow?) async throws -> Bool {
        guard let host = window?.contentView else { return false }
        let context = LAContext()
        guard FingerprintState.read(context) == .ready else { return false }
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        let panel = TouchIDPrompt(context: context)
        panel.present(in: host)
        prompt = context
        defer {
            panel.removeFromSuperview()
            context.invalidate()
            if prompt === context { prompt = nil }
        }
        guard panel.fingerprint.window === window, !panel.fingerprint.bounds.isEmpty else { return false }
        return try await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, localizedReason: "解锁个人资料")
    }

    func cancel() {
        prompt?.invalidate()
        prompt = nil
    }
}

/// No unlock token is persisted. A lock cancels both the prompt and its asynchronous result.
@MainActor final class AppLock: ObservableObject {
    enum Phase { case locked, checking, verifying, waitingForFocus, unlocked }

    @Published private(set) var phase = Phase.locked
    @Published private(set) var requirements: SecurityRequirements?
    @Published private(set) var message = ""
    let timeout: AutoLock
    var unlocked: Bool { phase == .unlocked && timeout.valid }
    var busy: Bool { phase != .locked && phase != .unlocked }
    private let device: DeviceSecurity
    private var operation: Task<Void, Never>?
    weak var presentationWindow: NSWindow?
    var canReveal: () -> Bool = { false }
    var didUnlock: (() -> Void)?

    init(device: DeviceSecurity, timeout: AutoLock? = nil) {
        self.device = device
        self.timeout = timeout ?? AutoLock()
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
        let current = await device.inspect()
        guard !Task.isCancelled, phase == .unlocked, timeout.check() else { return false }
        requirements = current
        guard current.ready else {
            timeout.expired?()
            return false
        }
        return true
    }

    func lock() {
        timeout.stop()
        operation?.cancel()
        operation = nil
        device.cancel()
        phase = .locked
        message = ""
    }

    func unlock() {
        guard phase == .locked else { return }
        phase = .checking
        message = ""
        operation = Task {
            defer {
                if !Task.isCancelled {
                    if phase == .checking || phase == .verifying { phase = .locked }
                    operation = nil
                }
            }
            let current = await device.inspect()
            guard !Task.isCancelled else { return }
            requirements = current
            guard current.ready, canReveal() else { return }
            phase = .verifying
            let success: Bool
            do {
                success = try await device.verify(in: presentationWindow)
            } catch {
                guard !Task.isCancelled else { return }
                success = false
                if let error = error as? LAError, [.userCancel, .systemCancel, .appCancel].contains(error.code) {
                    message = "已取消，PersonOS 仍处于锁定状态。"
                }
            }
            guard !Task.isCancelled else { return }
            let latest = await device.inspect()
            guard !Task.isCancelled else { return }
            requirements = latest
            guard latest.ready else { message = ""; return }
            guard success else {
                if message.isEmpty { message = "指纹验证未通过，请重试。" }
                return
            }
            // A successful response can precede AppKit activation. The idle deadline
            // already applies, and changing apps or locking still cancels this result.
            timeout.start()
            phase = .waitingForFocus
            revealIfActive()
        }
    }

    func revealIfActive() {
        guard phase == .waitingForFocus, canReveal(), timeout.check() else { return }
        phase = .unlocked
        didUnlock?()
    }
}
