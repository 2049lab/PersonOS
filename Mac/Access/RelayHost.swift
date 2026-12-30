import Combine
import Foundation

/// Scoped to a single unlock of a paired Mac. An old mailbox or even a replay
/// from the current mailbox must never process one phone action twice.
@MainActor final class RelayHost: ObservableObject {
    @Published private(set) var endpoint: LinkRelay?
    @Published private(set) var online = false
    @Published private(set) var issue = ""
    @Published private(set) var push = ""
    private var client: RelayClient?
    private var listening: Task<Void, Never>?
    private var notices = [String: Task<Void, Never>]()
    private var seen = [String: Date]()
    private var epoch = UUID().uuidString

    func start(_ client: RelayClient, handle: @escaping LinkListener.Handler) {
        if endpoint == client.endpoint, listening != nil { return }
        stop()
        endpoint = client.endpoint
        self.client = client
        let session = epoch
        listening = Task { [weak self] in
            var started = false
            var delay = 1
            while !Task.isCancelled, self?.epoch == session {
                do {
                    let response = try await client.next(epoch: session, ready: started)
                    guard self?.epoch == session, !Task.isCancelled else { return }
                    started = true
                    delay = 1
                    self?.connected(response)
                    if let packet = response.packet {
                        try await self?.process(packet, client: client, session: session, handle: handle)
                    }
                } catch {
                    guard self?.epoch == session, !Task.isCancelled else { return }
                    self?.online = false
                    self?.issue = (error as? LinkFailure)?.reason ?? String(localized: "中继连接中断，正在重试。")
                    started = false
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    delay = min(delay * 2, 15)
                }
            }
        }
    }

    private func connected(_ response: RelayResponse) {
        if !online { online = true }
        if !issue.isEmpty { issue = "" }
        updatePushState(response)
    }

    private func updatePushState(_ response: RelayResponse) {
        let label = response.pushAvailable != true ? String(localized: "服务端未配置推送") :
            response.pushEnabled == true ? String(localized: "iPhone 已开启提醒") : String(localized: "可在 iPhone 开启提醒")
        if push != label { push = label }
    }

    private func process(_ packet: RelayPacket, client: RelayClient, session: String,
                         handle: @escaping LinkListener.Handler) async throws {
        let call = try client.read(packet, epoch: session)
        let now = Date()
        seen = seen.filter { $0.value > now }
        guard seen.count < 512, seen[packet.id] == nil else { throw LinkFailure(String(localized: "已忽略重复请求。")) }
        seen[packet.id] = now.addingTimeInterval(65)
        let result: LinkReply
        do { result = try await handle(call) }
        catch let error as LinkFailure { result = LinkReply(error: error.reason) }
        catch { result = LinkReply(error: String(localized: "Mac 未能完成操作，请稍后重试。")) }
        if call.action == .disconnect, epoch != session {
            // This listener was just cancelled. Revoke both credentials atomically with the last receipt.
            Task {
                do { try await client.respond(LinkReply(error: result.error), to: packet, finish: true) }
                catch { try? await client.revoke() }
            }
        } else if epoch == session, !Task.isCancelled {
            try await client.respond(result, to: packet)
        }
    }

    func notify(id: String, expires: Double) {
        guard let client, notices[id] == nil, expires > Date().timeIntervalSince1970 else { return }
        let session = epoch
        notices[id] = Task { [weak self] in
            defer { self?.notices[id] = nil }
            do {
                let result = try await client.notify(id: id, expires: expires)
                if self?.epoch == session { self?.updatePushState(result) }
            } catch {
                if self?.epoch == session { self?.push = String(localized: "推送未确认，可在手机授权页查看") }
            }
        }
    }

    func stop(revoke: Bool = false, finishing: Bool = false) {
        let previous = epoch
        epoch = UUID().uuidString
        listening?.cancel()
        listening = nil
        for task in notices.values { task.cancel() }
        notices.removeAll()
        seen.removeAll()
        if !finishing, let client {
            Task {
                if revoke { try? await client.revoke() }
                else { try? await client.pause(epoch: previous) }
            }
        }
        client = nil
        endpoint = nil
        online = false
        issue = ""
        push = ""
    }
}
