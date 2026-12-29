import Combine
import Foundation

/// One bounded writer per destination. A new file commit only wakes this loop,
/// never starts another upload of the same item.
@MainActor final class StudioClient: ObservableObject {
    weak var gateway: StudioGateway?
    @Published private(set) var connected = false
    @Published private(set) var issue = ""
    @Published private(set) var modelIssue = ""
    @Published private(set) var pending = 0
    @Published private(set) var lastContact: Date?
    @Published private(set) var choices = [StudioModel]()
    private(set) var box: StudioOutbox?
    private var refresh: Task<Void, Never>?
    private var upload: Task<Void, Never>?
    private var offering: Task<Void, Never>?
    private var epoch = UUID()
    private var dirty = false
    private var peer: StudioPeer?

    func start(_ destination: StudioPeer?) {
        guard let destination, peer == nil else { return }
        peer = destination
        if destination.rights.contains(.collect) {
            do { box = try StudioOutbox(folder: Library.support.appendingPathComponent("Studio"), peer: destination) }
            catch { issue = "待同步队列无法打开，请检查磁盘。"; return }
        }
        refresh = Task { [weak self] in
            while !Task.isCancelled {
                self?.flush()
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
            }
        }
        if destination.rights.contains(.provider), let route = destination.offer {
            offering = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await self?.offer(destination, route: route)
                        if !Task.isCancelled { self?.modelIssue = "" }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.modelIssue = "模型暂未连接，请检查模型与分析权限。"
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                    }
                }
            }
        }
    }

    func stop() {
        epoch = UUID()
        refresh?.cancel()
        upload?.cancel()
        offering?.cancel()
        peer = nil
        box = nil
        upload = nil
        lastContact = nil
        choices = []
        issue = ""
        modelIssue = ""
        pending = 0
        connected = false
    }

    private func offer(_ peer: StudioPeer, route: String) async throws {
        guard let gateway, let model = gateway.resolve(route), await gateway.local.allowsExternalAnalysis(),
              gateway.current, !Task.isCancelled else { throw LinkFailure() }
        guard let request = try await peer.call(.offer(route: route, name: model.name)).prompt else { return }
        guard gateway.current, !Task.isCancelled, gateway.config.upstream?.offer == route,
              gateway.resolve(route) != nil, await gateway.local.allowsExternalAnalysis() else { throw LinkFailure() }
        try await gateway.local.logDeviceAccess("为主机调用 \(model.name) · \(request.excerpts.count) 条摘录")
        try Task.checkCancellation()
        let output = try? await PicoHarness.studio(model, request: request)
        guard gateway.current, gateway.resolve(route) != nil, !Task.isCancelled,
              await gateway.local.allowsExternalAnalysis() else { throw LinkFailure() }
        _ = try await peer.call(.answer(id: request.id, route: route, text: output))
        if output == nil { throw LinkFailure() }
    }

    func flush() {
        guard let peer, let gateway, gateway.current else { return }
        guard upload == nil else { dirty = true; return }
        dirty = false
        let token = epoch
        upload = Task { [weak self] in
            guard let self else { return }
            defer {
                if token == epoch {
                    upload = nil
                    if dirty && connected { flush() }
                }
            }
            do {
                let count = try await box?.count() ?? 0
                guard epoch == token else { return }
                pending = count
                let status = try await peer.call(.status)
                guard token == epoch else { return }
                connected = true
                choices = status.models ?? []
                lastContact = Date()
                issue = ""
                guard let box, count > 0 else { return }
                var after = 0
                for index in 0..<32 {
                    guard try await gateway.local.agentsAllowed() else { issue = "已暂停同步"; return }
                    let enabled = try await gateway.local.activeAgents().intersection(peer.sources)
                    guard let item = try await box.next(sources: enabled, after: after) else { break }
                    guard token == epoch, gateway.current else { return }
                    after = Int(item.seq) ?? 0
                    do {
                        guard let receipt = try await peer.call(.upload(item.packet)).receipt else { throw LinkFailure() }
                        try await box.confirm(item, receipt: receipt)
                    } catch let error as LinkFailure {
                        guard token == epoch else { return }
                        issue = error.reason
                        if case .none = try? await peer.call(.status) { throw error }
                    }
                    if index == 31 && issue.isEmpty { dirty = true }
                }
                let left = try await box.count()
                guard token == epoch else { return }
                pending = left
            } catch {
                guard token == epoch else { return }
                connected = false
                choices = []
                issue = "主机暂不可用，待同步内容保留在本机。"
            }
        }
    }
}
