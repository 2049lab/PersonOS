import Foundation
import os

/// Only the serial queue touches the pipes. Drain short cancelled searches to
/// keep the index warm, but never wait a full worker timeout for a stale reply.
final class KristalSearchPipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.personos.local.original-search", qos: .userInitiated)
    private let pipe = KristalJSONPipe(script: "original_search", timeout: 40)
    private struct Session {
        var enabled = true
        var generation = 0
        var requests = 0
        var worker: KristalJSONPipe.Worker?
        var lastUse: ContinuousClock.Instant?

        func shouldWarm() -> Bool {
            guard enabled, requests == 0 else { return false }
            // The worker exits after five idle minutes. Only a focus or unlock
            // near that boundary should ask a running worker to stay available.
            guard let lastUse, worker?.isRunning == true else { return true }
            return lastUse.duration(to: .now) >= .seconds(270)
        }
    }
    private let session = OSAllocatedUnfairLock(initialState: Session())
    private struct Warm: Encodable {
        let warm = true
        let archive = Library.kristal.path
    }
    private struct Acknowledgement: Decodable { let ready: Bool }

    private func connected(_ worker: KristalJSONPipe.Worker, generation: Int) {
        session.withLock {
            guard $0.generation == generation else { return }
            if $0.worker !== worker { $0.lastUse = nil }
            $0.worker = worker
        }
    }

    private func checkSession(_ generation: Int) throws {
        guard session.withLock({ $0.generation == generation }) else { throw CancellationError() }
    }

    func warm() {
        guard let generation = session.withLock({ $0.shouldWarm() ? $0.generation : nil }) else { return }
        queue.async(qos: .utility, flags: .enforceQoS) {
            let reply = try? self.pipe.send(Warm(), as: Acknowledgement.self, connected: {
                self.connected($0, generation: generation)
            }, checkCancellation: { try self.checkSession(generation) }) {
                self.session.withLock { $0.generation == generation && $0.shouldWarm() }
            }
            // A false acknowledgement means preparation continues in Python.
            if case .success = reply {
                self.session.withLock { if $0.generation == generation { $0.lastUse = .now } }
            }
        }
    }

    func call<Request: Encodable & Sendable, Reply: Decodable & Sendable>(
        _ request: Request, as: Reply.Type
    ) async throws -> Reply {
        try Task.checkCancellation()
        let pending = OSAllocatedUnfairLock<CheckedContinuation<Reply, Error>?>(initialState: nil)
        @Sendable func finish(_ result: Result<Reply, Error>) {
            let continuation = pending.withLock { current in
                defer { current = nil }
                return current
            }
            continuation?.resume(with: result)
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                pending.withLock { $0 = continuation }
                guard !Task.isCancelled else { return finish(.failure(CancellationError())) }
                guard let generation = session.withLock({ state -> Int? in
                    guard state.enabled else { return nil }
                    state.requests += 1
                    return state.generation
                }) else { return finish(.failure(CancellationError())) }
                queue.async {
                    var drainUntil: ContinuousClock.Instant?
                    let reply = Result {
                        try self.pipe.send(request, as: Reply.self, connected: {
                            self.connected($0, generation: generation)
                        }, checkCancellation: {
                            try self.checkSession(generation)
                            guard pending.withLock({ $0 == nil }) else { return }
                            if let drainUntil {
                                if ContinuousClock.now >= drainUntil { throw CancellationError() }
                            } else {
                                drainUntil = .now + .milliseconds(500)
                            }
                        }) {
                            pending.withLock { $0 != nil } && self.session.withLock { $0.generation == generation }
                        }
                    }
                    let current = self.session.withLock {
                        guard $0.generation == generation else { return false }
                        $0.requests -= 1
                        if case .success(.success) = reply { $0.lastUse = .now }
                        return true
                    }
                    guard current else { return finish(.failure(CancellationError())) }
                    switch reply {
                    case let .success(.success(value)):
                        finish(.success(value))
                    case .failure(let fault as ArchiveHealth.Fault) where fault != .invalidReply:
                        // An unavailable worker permits an offline read. A worker rejection,
                        // bad response or changed snapshot must not widen the result set.
                        finish(.failure(LocalFailure(String(localized: "本机搜索暂时不可用，请稍后重试。"))))
                    case .success(.failure(_, true)):
                        finish(.failure(IndexRevisionChanged()))
                    case .failure(let cancellation as CancellationError):
                        finish(.failure(cancellation))
                    default:
                        finish(.failure(LinkFailure()))
                    }
                }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    func resume() { session.withLock { $0.enabled = true } }

    func close() {
        // Invalidate the active I/O and queued reads together. Enqueue shutdown
        // before resume can admit new work. Python owns encoder cleanup.
        let worker = session.withLock {
            let worker = $0.worker
            $0 = Session(enabled: false, generation: $0.generation + 1)
            queue.async { self.pipe.disconnect() }
            return worker
        }
        // applicationWillTerminate may exit before the queue runs.
        worker?.terminate()
    }
}
