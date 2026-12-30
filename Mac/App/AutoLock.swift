import Combine
import CoreGraphics
import Foundation

enum LockInterval: Int, CaseIterable {
    case minute = 60, fiveMinutes = 300, tenMinutes = 600, fifteenMinutes = 900
    case halfHour = 1800, hour = 3600, twoHours = 7200, fourHours = 14400
    var title: String {
        rawValue < 3600 ? String(localized: "\(String(rawValue / 60)) 分钟") : String(localized: "\(String(rawValue / 3600)) 小时")
    }
}

enum DeviceUnlock: String, CaseIterable, Hashable {
    case always, eightHours, off
    var title: String {
        switch self {
        case .always: String(localized: "始终")
        case .eightHours: String(localized: "8 小时")
        case .off: String(localized: "关")
        }
    }

    func permits(elapsed: Duration) -> Bool {
        guard elapsed >= .zero else { return false }
        switch self {
        case .always: return true
        case .eightHours: return elapsed < .seconds(8 * 3600)
        case .off: return false
        }
    }
}

/// Presets fill in two independent choices. Saving one never changes the other.
struct MacLockPolicy: Hashable {
    var device: DeviceUnlock
    var idle: LockInterval

    static let convenient = Self(device: .always, idle: .hour)
    static let balanced = Self(device: .eightHours, idle: .hour)
    static let strict = Self(device: .off, idle: .tenMinutes)
    static let presets = [convenient, balanced, strict]

    var preset: String {
        switch self {
        case .convenient: String(localized: "方便")
        case .balanced: String(localized: "平衡")
        case .strict: String(localized: "严格")
        default: String(localized: "自定义")
        }
    }
}

/// Read the age of the last hardware input across macOS, never its contents.
/// Only a successful authentication starts a session. Focus changes never reset it.
@MainActor final class AutoLock: ObservableObject {
    private static let preference = "security.lockAfterIdle"
    private static let devicePreference = "security.unlockWithMac"
    private let now: () -> TimeInterval
    private let idleTime: () -> TimeInterval
    private let defaults: UserDefaults
    private var lastActivity: TimeInterval?
    private var timer: Task<Void, Never>?
    @Published private(set) var policy: MacLockPolicy
    var interval: LockInterval { policy.idle }
    var expired: (() -> Void)?

    init(defaults: UserDefaults = .standard,
         now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         idleTime: @escaping () -> TimeInterval = {
             // kCGAnyInputEventType is a C macro, unavailable as a named Swift case.
             CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: .max)!)
         }) {
        self.defaults = defaults
        self.now = now
        self.idleTime = idleTime
        let device = defaults.string(forKey: Self.devicePreference).flatMap(DeviceUnlock.init(rawValue:)) ?? .off
        policy = MacLockPolicy(device: device, idle: LockInterval(rawValue: defaults.integer(forKey: Self.preference)) ?? .fiveMinutes)
        defaults.removeObject(forKey: "security.lockAfterLeaving")
    }

    func set(_ value: LockInterval) {
        apply(MacLockPolicy(device: policy.device, idle: value))
    }

    func apply(_ value: MacLockPolicy) {
        guard lastActivity == nil || check() else { return }
        policy = value
        defaults.set(value.idle.rawValue, forKey: Self.preference)
        defaults.set(value.device.rawValue, forKey: Self.devicePreference)
        if lastActivity != nil, check() { schedule() }
    }

    private var duration: TimeInterval { Double(interval.rawValue) }
    var valid: Bool { lastActivity.map { now() - $0 < duration } ?? false }

    func start() {
        lastActivity = now()
        schedule()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        lastActivity = nil
    }

    @discardableResult func check() -> Bool {
        guard let previous = lastActivity else { return false }
        let instant = now()
        let idle = idleTime()
        let latest = instant - idle
        // After a missed timer, the first input following a full idle interval cannot revive access.
        guard idle.isFinite, idle >= 0, instant >= previous,
              latest - previous < duration, instant - max(previous, latest) < duration else {
            stop()
            expired?()
            return false
        }
        lastActivity = max(previous, latest)
        return true
    }

    private func schedule() {
        timer?.cancel()
        timer = Task { [weak self] in
            while let delay = self?.nextSample {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                guard self?.check() == true else { return }
            }
        }
    }

    /// Sample before the deadline to credit activity in other apps, including during a long absence.
    private var nextSample: TimeInterval? {
        guard let lastActivity else { return nil }
        return max(0, min(30, lastActivity + duration - now()))
    }
}
