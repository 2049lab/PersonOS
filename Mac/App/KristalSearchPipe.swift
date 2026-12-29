import Foundation
import os

/// Only the serial queue touches the worker. A cancelled caller can leave immediately
/// while the queue drains its reply and keeps the in-memory index warm.
final class KristalSearchPipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.personos.local.original-search", qos: .userInitiated)
    private let pipe = KristalJSONPipe(script: "original_search", timeout: 40)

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
                queue.async {
                    let reply = try? self.pipe.send(request, as: Reply.self) { pending.withLock { $0 != nil } }
                    if case .success(let value) = reply {
                        finish(.success(value))
                    } else {
                        finish(.failure(LocalFailure("本机搜索暂时不可用，请稍后重试。")))
                    }
                }
            }
        } onCancel: {
            finish(.failure(CancellationError()))
        }
    }

    func close() {
        queue.async { self.pipe.disconnect() }
    }
}
