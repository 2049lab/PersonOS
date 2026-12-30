import Foundation

/// One speculative metadata read per welcome window. Concurrent callers share
/// the task, then the next visit gets a fresh read. Never retain consent here.
@MainActor final class WelcomeProbe<Value: Sendable> {
    typealias Read = @MainActor () async throws -> Value
    private var pending: Task<Value, Error>?
    private(set) var revision = 0

    deinit { pending?.cancel() }

    @discardableResult
    func start(_ read: @escaping Read) -> Task<Value, Error> {
        if let pending { return pending }
        let task = Task(priority: .utility) {
            try Task.checkCancellation()
            return try await read()
        }
        pending = task
        return task
    }

    func value(_ read: @escaping Read) async throws -> Value {
        let token = revision
        let task = start(read)
        defer { if pending == task { pending = nil } }
        let value = try await task.value
        try Task.checkCancellation()
        guard token == revision else { throw CancellationError() }
        return value
    }

    func invalidate() {
        revision &+= 1
        pending?.cancel()
        pending = nil
    }
}
