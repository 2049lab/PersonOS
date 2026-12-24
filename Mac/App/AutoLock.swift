import Combine
import CoreGraphics
import Foundation

enum LockInterval: Int, CaseIterable {
    case minute = 60, fiveMinutes = 300, fifteenMinutes = 900
    var title: String { "\(rawValue / 60) 分钟" }
}

/// Read the age of the last hardware input across macOS, never its contents.
/// Only a successful authentication starts a session. Focus changes never reset it.
@MainActor final class AutoLock: ObservableObject {
    private static let preference = "security.lockAfterIdle"
    private let now: () -> TimeInterval
    private let idleTime: () -> TimeInterval
    private let defaults: UserDefaults
    private var lastActivity: TimeInterval?
    private var timer: Task<Void, Never>?
    @Published private(set) var interval: LockInterval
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
        interval = LockInterval(rawValue: defaults.integer(forKey: Self.preference)) ?? .fiveMinutes
        defaults.removeObject(forKey: "security.lockAfterLeaving")
    }

    func set(_ value: LockInterval) {
        guard lastActivity == nil || check() else { return }
        interval = value
        defaults.set(value.rawValue, forKey: Self.preference)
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
