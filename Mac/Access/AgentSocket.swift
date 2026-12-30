import Darwin
import Foundation

/// What the caller wants to recover is independent of which sources it may read.
struct AgentContext: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case auto, session, project, decision, person, event, knowledge, preference, original
    }
    enum Intent: String, Codable, CaseIterable, Sendable {
        case auto, `continue`, review, research, verify
    }

    enum Source: String, Codable, CaseIterable, Sendable {
        case codex, claude, chatgpt, gemini, hermes, opencode, openclaw, dsh, kimi
        case browser, manual, files, agents, wechat
    }

    var type = Kind.auto
    var intent = Intent.auto
    var maxChars = 4_000
    var source: Source?

    var valid: Bool { (256...16_000).contains(maxChars) }
    var operation: String { source == nil ? "context-v1" : "source-v1" }
    var fields: [String] {
        ["context-v1", type.rawValue, intent.rawValue, String(maxChars)] + (source.map { ["source-v1", $0.rawValue] } ?? [])
    }
}

struct AgentQuery: Codable, Sendable {
    let client, purpose, query, scope: String
    let limit: Int
    var authentication: AgentProof?
    var plugin: LocalAgent?
    var operation: String?
    var contextType: AgentContext.Kind?
    var intent: AgentContext.Intent?
    var maxChars: Int?
    var source: AgentContext.Source?
    var nodeReview: Bool { operation == (context == nil ? NodeReview.operation : NodeReview.contextOperation) }

    enum CodingKeys: String, CodingKey {
        case client, purpose, query, scope, limit, authentication, plugin, operation, intent, source
        case contextType = "context_type", maxChars = "max_chars"
    }

    var context: AgentContext? {
        guard contextType != nil || intent != nil || maxChars != nil || source != nil else { return nil }
        return AgentContext(type: contextType ?? .auto, intent: intent ?? .auto,
                            maxChars: maxChars ?? AgentContext().maxChars, source: source)
    }

    var valid: Bool {
        func line(_ value: String, maximum: Int) -> Bool {
            guard value.unicodeScalars.count <= maximum,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return value.unicodeScalars.allSatisfy {
                switch $0.properties.generalCategory {
                case .control, .format, .surrogate, .lineSeparator, .paragraphSeparator: false
                default: true
                }
            }
        }
        if let context {
            guard context.valid, let scope = ContextScope(rawValue: scope),
                  AgentQuery.hybridTopic(query, in: scope) != nil, !AgentHandoff.reserved(query) else { return false }
        }
        if nodeReview {
            guard authentication == nil, plugin == nil,
                  let scope = ContextScope(rawValue: scope), AgentQuery.hybridTopic(query, in: scope) != nil,
                  !AgentHandoff.reserved(query) else { return false }
        } else if operation != context?.operation {
            // Older apps reject unknown operations before displaying a review.
            return false
        }
        if let plugin, !plugin.hasPlugin || client != plugin.name { return false }
        if AgentHandoff.reserved(query), scope != "session" || AgentHandoff(query) == nil { return false }
        return line(client, maximum: 80) && line(purpose, maximum: 300) &&
            (query.isEmpty || line(query, maximum: 256)) &&
            ContextScope(rawValue: scope) != nil && (1...20).contains(limit)
    }
}

struct AgentAnswer: Codable, Sendable {
    enum Status: String, Codable { case approved, denied, expired, busy, unavailable, invalid }
    let status: Status
    var items: [LinkedItem] = []
}

/// A local caller can only submit a request and wait. It cannot access the owner's
/// decision interface. Do not infer a verified application identity from its name.
@MainActor final class AgentSocket {
    typealias Handler = (String, AgentQuery, Int32, String?) -> Void
    var received: Handler?
    var cancelled: ((String) -> Void)?
    private var listener: DispatchSourceRead?
    private var peers: [String: Peer] = [:]
    private var socketPath = ""
    private var lockFD: Int32 = -1
    private struct Peer {
        let fd: Int32
        let pid: Int32
        let source: DispatchSourceRead
        var bytes = Data()
        var submitted = false
        var challenge: String?
    }

    // Darwin limits sun_path to 104 bytes. Only the bind argument needs an alias.
    // The socket, its lease and all permission checks stay in the original directory.
    nonisolated fileprivate static func withAddress(directory: URL, path: String,
        _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var address = sockaddr_un()
        func usePath(_ name: String) -> Int32 {
            guard name.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return -1 }
            address.sun_family = sa_family_t(AF_UNIX)
            address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: name.utf8) }
            return withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
        }
        if path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) { return usePath(path) }
        var template = Array("/private/tmp/personos.XXXXXXXX".utf8CString)
        guard mkdtemp(&template) != nil else { return -1 }
        let temporary = String(cString: template)
        defer { rmdir(temporary) }
        let alias = temporary + "/library"
        guard symlink(directory.path, alias) == 0 else { return -1 }
        defer { unlink(alias) }
        return usePath(alias + "/access.sock")
    }

    func start(directory: URL) throws {
        guard listener == nil else { return }
        let failure = LocalFailure(String(localized: "无法打开本机授权通道，请检查是否已运行另一个 PersonOS。"))
        let path = directory.appendingPathComponent("access.sock").path
        let lease = open(path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lease >= 0 else { throw failure }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer {
            if listener == nil { close(lease); if fd >= 0 { close(fd) } }
        }
        guard flock(lease, LOCK_EX | LOCK_NB) == 0, fd >= 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw failure }
        var info = stat()
        if lstat(path, &info) == 0 {
            guard info.st_uid == getuid(), (info.st_mode & S_IFMT) == S_IFSOCK, unlink(path) == 0 else { throw failure }
        }
        let bound = Self.withAddress(directory: directory, path: path) { Darwin.bind(fd, $0, $1) }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else { throw failure }
        lockFD = lease
        socketPath = path
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.acceptOne(fd) }
        source.setCancelHandler { close(fd) }
        listener = source
        source.resume()
    }

    private func acceptOne(_ listenerFD: Int32) {
        let fd = accept(listenerFD, nil, nil)
        guard fd >= 0 else { return }
        var uid = uid_t(), gid = gid_t(), pid = pid_t(), size = socklen_t(MemoryLayout<pid_t>.size)
        guard peers.count < 12, getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
              fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { close(fd); return }
        let id = UUID().uuidString
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.readLine(id) }
        source.setCancelHandler { close(fd) }
        peers[id] = Peer(fd: fd, pid: pid, source: source)
        source.resume()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            if self?.peers[id]?.submitted == false { self?.answer(id, AgentAnswer(status: .invalid)) }
        }
    }

    private func readLine(_ id: String) {
        guard var peer = peers[id] else { return }
        var chunk = [UInt8](repeating: 0, count: 8193)
        let count = Darwin.read(peer.fd, &chunk, chunk.count)
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0, !peer.submitted else {
            peers.removeValue(forKey: id)?.source.cancel()
            cancelled?(id)
            return
        }
        peer.bytes.append(contentsOf: chunk.prefix(count))
        guard peer.bytes.count <= 8192 else { answer(id, AgentAnswer(status: .invalid)); return }
        guard let end = peer.bytes.firstIndex(of: 10) else { peers[id] = peer; return }
        if peer.bytes == Data("PERSONOS-AUTH-1\n".utf8), peer.challenge == nil {
            // One challenge per peer. Proofs also cover the kernel-reported PID
            // so a second local process cannot relay another client's signature.
            let challenge = UUID().uuidString
            peer.challenge = challenge
            peer.bytes = Data()
            peers[id] = peer
            let data = Data((challenge + "\n").utf8)
            let sent = data.withUnsafeBytes { Darwin.write(peer.fd, $0.baseAddress!, $0.count) }
            if sent != data.count { peers.removeValue(forKey: id)?.source.cancel() }
            return
        }
        guard end + 1 == peer.bytes.count,
              let fields = try? JSONSerialization.jsonObject(with: peer.bytes) as? [String: Any],
              fields["operation"] == nil || fields["operation"] is String,
              fields["text"] == nil, fields["requestID"] == nil,
              let query = try? JSONDecoder().decode(AgentQuery.self, from: peer.bytes),
              query.valid, (query.authentication == nil) == (peer.challenge == nil) else {
            answer(id, AgentAnswer(status: .invalid))
            return
        }
        peer.submitted = true
        peers[id] = peer
        received?(id, query, peer.pid, peer.challenge)
    }

    func verified(_ id: String, plugin: LocalAgent,
                  using verify: (LocalAgent, Int32, Int32) -> Bool) -> Bool {
        guard let peer = peers[id], peer.submitted else { return false }
        return verify(plugin, peer.pid, peer.fd)
    }

    func answer(_ id: String, _ result: AgentAnswer) {
        guard let peer = peers.removeValue(forKey: id) else { return }
        let fd = fcntl(peer.fd, F_DUPFD_CLOEXEC, 0)
        peer.source.cancel()
        guard fd >= 0 else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            defer { close(fd) }
            guard var bytes = try? JSONEncoder().encode(result) else { return }
            bytes.append(10)
            var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let deadline = ProcessInfo.processInfo.systemUptime + 3
            bytes.withUnsafeBytes { buffer in
                var cursor = 0
                while cursor < buffer.count, ProcessInfo.processInfo.systemUptime < deadline,
                      poll(&descriptor, 1, 1000) > 0 {
                    let sent = Darwin.write(fd, buffer.baseAddress!.advanced(by: cursor), buffer.count - cursor)
                    guard sent > 0 else { return }
                    cursor += sent
                }
            }
        }
    }

    func stop() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        for peer in peers.values { peer.source.cancel() }
        peers.removeAll()
        unlink(socketPath)
        close(lockFD)
        lockFD = -1
    }
}

/// The standalone receiver and the app have separate pairing stores. Only
/// relay an explicitly requested review over the owner's local socket. Never
/// copy the peer key to the app or substitute a direct library read.
enum NodeReview {
    static let operation = "review-shared-v1"
    static let contextOperation = "review-shared-v2"

    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        func cancel() { lock.withLock { stopped = true } }
        var cancelled: Bool { lock.withLock { stopped } }
    }

    static func request(_ query: AgentQuery, directory: URL = Library.support) async throws -> [LinkedItem] {
        let token = Cancellation()
        let rows: [LinkedItem] = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try exchange(query, directory: directory, token: token) })
                }
            }
        } onCancel: { token.cancel() }
        try Task.checkCancellation()
        return rows
    }

    private static func exchange(_ query: AgentQuery, directory: URL, token: Cancellation) throws -> [LinkedItem] {
        let unavailable = LinkFailure(String(localized: "请在接收端打开支持逐次审批的 PersonOS。"))
        var request = query
        request.operation = query.context == nil ? operation : contextOperation
        guard request.valid, !token.cancelled else { throw unavailable }
        let path = directory.appendingPathComponent("access.sock").path
        var info = stat()
        guard lstat(path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFSOCK,
              info.st_mode & 0o077 == 0 else { throw unavailable }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        var flag: Int32 = 1
        var uid = uid_t(), gid = gid_t()
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0,
              AgentSocket.withAddress(directory: directory, path: path, { Darwin.connect(fd, $0, $1) }) == 0,
              getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw unavailable }
        var payload = try JSONEncoder().encode(request)
        payload.append(10)
        guard payload.count <= 8192, !token.cancelled,
              payload.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress!, $0.count) }) == payload.count
        else { throw unavailable }
        var response = Data(), chunk = [UInt8](repeating: 0, count: 32_768)
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let deadline = ProcessInfo.processInfo.systemUptime + 87
        while !token.cancelled, ProcessInfo.processInfo.systemUptime < deadline {
            let ready = poll(&descriptor, 1, 200)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw unavailable }
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count > 0, response.count + count <= LinkWire.maxReply else { throw unavailable }
            response.append(contentsOf: chunk.prefix(count))
            if response.last == 10 {
                let answer = try JSONDecoder().decode(AgentAnswer.self, from: response)
                guard answer.status == .approved, answer.items.count <= query.limit,
                      answer.items.reduce(0, { $0 + $1.text.unicodeScalars.count }) <= (query.context ?? AgentContext()).maxChars
                else {
                    throw LinkFailure(String(localized: "申请未获批准或已结束，请勿自动重试。"))
                }
                return answer.items
            }
        }
        throw unavailable
    }
}
