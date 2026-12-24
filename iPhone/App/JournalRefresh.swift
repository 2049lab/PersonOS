import BackgroundTasks
import UIKit

/// iOS decides whether to grant a background run. Never reduce file protection to obtain one.
@MainActor enum JournalRefresh {
    static let identifier = "com.galapand.personos.context.journals"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            Task { @MainActor in
                schedule()
                let work = Task {
                    guard UIApplication.shared.applicationState == .background,
                          UIApplication.shared.isProtectedDataAvailable else { return false }
                    do {
                        let key = PairingKey()
                        guard let mac = try key.load() else { return true }
                        try await JournalSync.exchange(mac: mac, library: .init(), key: key, session: nil)
                        return !Task.isCancelled
                    } catch { return false }
                }
                task.expirationHandler = { work.cancel() }
                let active = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification,
                                                                   object: nil, queue: .main) { _ in work.cancel() }
                let success = await work.value
                NotificationCenter.default.removeObserver(active)
                task.setTaskCompleted(success: success)
            }
        }
    }

    private static var finishing: Task<Void, Never>?

    static func cancelFlush() {
        finishing?.cancel()
        finishing = nil
    }

    /// Finish a pending text save if the user leaves the app immediately after typing.
    static func flush() {
        cancelFlush()
        let app = UIApplication.shared
        guard app.isProtectedDataAvailable else { return }
        let token = app.beginBackgroundTask(withName: "Finish journal save") { cancelFlush() }
        guard token != .invalid else { return }
        finishing = Task {
            defer { app.endBackgroundTask(token) }
            let key = PairingKey()
            guard let mac = try? key.load() else { return }
            // If this brief run expires the original on-disk pending flag drives the next attempt.
            _ = try? await JournalSync.exchange(mac: mac, library: .init(), key: key, session: nil)
        }
    }

    static func schedule() {
        let scheduler = BGTaskScheduler.shared
        scheduler.cancel(taskRequestWithIdentifier: identifier)
        guard let mac = try? PairingKey().load(),
              (try? NoteLibrary().checkpoint(for: mac.journalPeer).paused) == false else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date().addingTimeInterval(15 * 60)
        try? scheduler.submit(request)
    }
}
