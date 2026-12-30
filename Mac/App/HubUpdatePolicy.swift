import Foundation

/// The source is part of the ID. A release seen in one market never silences another.
struct HubUpdatePolicy: Codable, Equatable {
    static let periods = [6, 12, 24, 72, 168]
    static let retryDelay: TimeInterval = 30 * 60

    var automatic = true
    var intervalHours = 6
    var notifications = false
    private(set) var lastCheck: Date?
    private var lastFailure: Date?
    private var seen = [String: String]()
    private var notified = [String: String]()

    static func read(from defaults: UserDefaults, key: String) -> Self {
        guard let data = defaults.data(forKey: key),
              let policy = try? JSONDecoder().decode(Self.self, from: data),
              periods.contains(policy.intervalHours) else { return Self() }
        return policy
    }

    func save(to defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: key) }
    }

    func delay(at now: Date) -> TimeInterval? {
        guard automatic else { return nil }
        let interval = TimeInterval(intervalHours * 3600)
        let (last, period) = lastFailure.map { ($0, Self.retryDelay) } ?? (lastCheck ?? .distantPast, interval)
        let elapsed = now.timeIntervalSince(last)
        return elapsed < 0 ? 0 : max(0, period - elapsed)
    }

    mutating func checked(at now: Date, success: Bool, partialFailure: Bool = false) {
        if success { lastCheck = now }
        lastFailure = success && !partialFailure ? nil : now
    }

    /// One release per installed package. Local ZIPs have no remote update channel.
    static func releases(in entries: [HubEntry]) -> [String: String] {
        var result = [String: String]()
        for entry in entries where entry.canInstall && entry.isUpdate && !entry.isLocal {
            result[entry.id] = entry.package.version
        }
        return result
    }

    private static func newer(_ candidates: [String: String], than known: [String: String]) -> [String: String] {
        candidates.filter { id, version in
            guard let prior = known[id] else { return true }
            return version.compare(prior, options: .numeric) == .orderedDescending
        }
    }

    func unseen(_ releases: [String: String]) -> [String: String] {
        Self.newer(releases, than: seen)
    }

    func pendingAlerts(_ releases: [String: String]) -> [String: String] {
        guard automatic, notifications else { return [:] }
        return Self.newer(unseen(releases), than: notified)
    }

    mutating func markSeen(_ releases: [String: String]) {
        seen.merge(unseen(releases)) { _, latest in latest }
    }

    mutating func markNotified(_ releases: [String: String]) {
        notified.merge(Self.newer(releases, than: notified)) { _, latest in latest }
    }
}
