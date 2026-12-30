import Combine
import Foundation

/// Optional managed deployment. Standalone users rely on Sparkle's scheduled checks.
@MainActor final class ReleaseNotices {
    static let shared = ReleaseNotices()
    private var subscription: AnyCancellable?
    private var listening: Task<Void, Never>?

    func start() {
        let updates = AppUpdates.shared
        guard case .direct(let channel) = updates.source, let build = UInt64(updates.build),
              let origin = UserDefaults.standard.string(forKey: "PersonOSReleaseNoticeOrigin"),
              let endpoint = ReleaseSignal.endpoint(origin, channel: channel.rawValue) else { return }
        subscription = updates.$automatic.removeDuplicates().sink { [weak self] (enabled: Bool) in
            self?.listening?.cancel()
            guard enabled else { return }
            self?.listening = Task {
                var threshold = build
                var backoff = 5
                while !Task.isCancelled {
                    do {
                        let next = try await ReleaseSignal.listen(endpoint, installed: threshold)
                        try Task.checkCancellation()
                        if !updates.checkAfterNotification() {
                            // A check just before publication may have covered an older feed.
                            try await Task.sleep(for: .seconds(310))
                            try Task.checkCancellation()
                            updates.checkAfterNotification()
                        }
                        threshold = next
                        backoff = 5
                    } catch {
                        guard !Task.isCancelled else { return }
                        try? await Task.sleep(for: .seconds(backoff + Int.random(in: 0...5)))
                        backoff = min(300, backoff * 2)
                    }
                }
            }
        }
    }
}
