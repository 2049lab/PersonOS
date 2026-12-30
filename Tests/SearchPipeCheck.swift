import Foundation

// Link's network transport is outside this standalone test.
struct LinkFailure: Error {}

@main struct SearchPipeCheck {
    struct Reply: Decodable, Sendable {
        let query: String
        let pid: Int32
        let size: Int
    }

    static func main() async {
        do { try await check() }
        catch { failCheck("Unexpected error (\(type(of: error)))") }
    }

    static func check() async throws {
        let pipe = KristalSearchPipe()
        defer { pipe.close() }
        func marker(_ name: String) -> URL { Library.support.appendingPathComponent(name) }
        func waitFor(_ name: String) async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !FileManager.default.fileExists(atPath: marker(name).path) {
                guard ContinuousClock.now < deadline else { failCheck("No worker marker for \(name)") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        @Sendable func search(_ query: String) async throws -> Reply {
            let reply = try await pipe.call(["query": query], as: Reply.self)
            guard reply.query == query else { failCheck("Wrong response for \(query)") }
            return reply
        }
        func cancel(_ task: Task<Reply, Error>) async throws {
            task.cancel()
            do { _ = try await task.value; failCheck("Cancelled query delivered a reply") }
            catch is CancellationError {}
        }

        pipe.warm()
        try await waitFor("warm")
        let first = try await search("first")
        requireCheck(try String(contentsOf: marker("warm"), encoding: .utf8) == String(first.pid))
        let short = Task { try await search("short") }
        try await waitFor("short")
        try await cancel(short)
        try Data().write(to: marker("release"))
        let reused = try await search("reused")
        requireCheck(first.pid == reused.pid)
        print("PASS · short cancelled reply drained, warm worker reused")

        let slow = Task { try await search("slow") }
        try await waitFor("slow")
        let start = ContinuousClock.now
        try await cancel(slow)
        let fresh = try await search("fresh")
        let elapsed = start.duration(to: .now)
        guard elapsed < .seconds(2), fresh.pid != reused.pid else {
            failCheck("New search waited \(elapsed) after cancellation, reused worker = \(fresh.pid == reused.pid)")
        }
        try await waitFor("slow-stopped")
        print("PASS · new worker answered in \(elapsed), stale worker shut down gracefully")

        let large = String(repeating: "a", count: 1 << 20)
        let roundTrip = try await pipe.call(["query": "large", "body": large], as: Reply.self)
        requireCheck(roundTrip.size == large.utf8.count)
        let stall = try await search("stall")
        let writing = Task { try await pipe.call(["query": "blocked", "body": large], as: Reply.self) }
        try await waitFor("writing")
        let blocked = ContinuousClock.now
        try await cancel(writing)
        let recovered = try await search("recovered")
        requireCheck(blocked.duration(to: .now) < .seconds(2) && recovered.pid != stall.pid)
        print("PASS · large request delivered intact, blocked write cancelled")

        let locked = Task { try await search("lock") }
        try await waitFor("lock")
        pipe.close()
        do { _ = try await search("disabled"); failCheck("Search admitted while closed") }
        catch is CancellationError {}
        pipe.resume()
        let resumed = try await search("resumed")
        do { _ = try await locked.value; failCheck("Stale result after resume") }
        catch is CancellationError {}
        requireCheck(resumed.pid != recovered.pid && !FileManager.default.fileExists(atPath: marker("disabled").path))
        try await waitFor("lock-stopped")
        requireCheck(try String(contentsOf: marker("signals"), encoding: .utf8) == "slow\nlock\n")
        print("PASS · close signals once, invalidates the previous session and permits resume")

        do { _ = try await search("changed"); failCheck("Changed snapshot accepted") }
        catch is IndexRevisionChanged {}
        do { _ = try await search("rejected"); failCheck("Worker rejection accepted") }
        catch is LinkFailure {}
        do { _ = try await search("malformed"); failCheck("Malformed reply accepted") }
        catch is LinkFailure {}
        print("PASS · snapshot changes, rejections and malformed replies fail closed")

        let timed = KristalJSONPipe(script: "original_search", timeout: 0.5)
        defer { timed.disconnect() }
        do {
            _ = try timed.send(["query": "timeout"], as: Reply.self, checkCancellation: {})
            failCheck("Deadline ignored")
        } catch ArchiveHealth.Fault.timeout {}
        guard case let .success(reply) = try timed.send(["query": "retry"], as: Reply.self, checkCancellation: {}),
              reply.query == "retry" else { failCheck("Search did not recover after timeout") }
        print("PASS · interruptible I/O times out and reconnects")
    }
}
