import Foundation

/// Onboarding records the cloud accounts the owner wants to connect. The
/// existing connector detail starts one login at a time, after another tap.
/// Calendar permission is a separate system decision and reads no events.
@MainActor final class WelcomeApps {
    private static let sources = ["calendar", "notion", "googledrive", "gmail", "github",
                                  "googlecalendar", "dropbox", "googlephotos", "linear", "trello"]
    private let cloud: CloudConnections
    private let apps: [String: CloudApp]
    private let canPresent: () -> Bool
    private let calendarStatus: () -> String
    private let calendarRequest: () async throws -> String
    private var saving = false

    convenience init(model: PersonModel) {
        self.init(cloud: model.cloud, catalog: CloudApp.catalog,
                  calendarStatus: AppleCalendarAccess.status, calendarRequest: AppleCalendarAccess.request) { [weak model] in
            model?.canPresent == true && model?.setupStage == .welcome
        }
    }

    init(cloud: CloudConnections, catalog: [CloudApp], calendarStatus: @escaping () -> String,
         calendarRequest: @escaping () async throws -> String, canPresent: @escaping () -> Bool) {
        self.cloud = cloud
        self.calendarStatus = calendarStatus
        self.calendarRequest = calendarRequest
        self.canPresent = canPresent
        apps = Dictionary(grouping: catalog, by: \.slug).compactMapValues { entries in
            guard entries.count == 1, let app = entries.first, Self.sources.contains(app.slug),
                  app.slug != "calendar" else { return nil }
            return app
        }
    }

    func handle(_ payload: [String: Any]) async throws -> [String: Any] {
        try requireAccess()
        guard let act = payload["act"] as? String, act == "status" || act == "save",
              act == "status" || payload["ids"] != nil,
              let ids = (payload["ids"] ?? [String]()) as? [String],
              ids.count <= Self.sources.count, Set(ids).count == ids.count,
              ids.allSatisfy(Self.sources.contains) else { throw LocalFailure("请选择列表中的应用。") }
        let permission = calendarStatus()
        if act == "status" || ids.isEmpty { return result(for: ids, permission: permission) }
        guard !saving else { throw LocalFailure("正在确认授权，请稍后再试。") }
        saving = true
        defer { saving = false }

        // Calendar's system prompt can briefly suspend the setup window.
        // Preserve explicit cloud choices before it appears, without starting OAuth.
        cloud.queue(ids.filter { apps[$0] != nil })
        if ids.contains("calendar"), permission == "notDetermined" || permission == "writeOnly" {
            let granted = try await calendarRequest()
            try requireAccess()
            return result(for: ids, permission: granted)
        }
        return result(for: ids, permission: permission)
    }

    private func requireAccess() throws {
        try Task.checkCancellation()
        guard canPresent() else { throw LocalFailure("请解锁 PersonOS 后重新打开引导。") }
    }

    private func calendar(_ permission: String) -> [String: String] {
        let state: String, detail: String
        switch permission {
        case "fullAccess":
            state = "connected"
            detail = "已允许访问日历。本步骤不会读取日程。"
        case "notDetermined", "writeOnly":
            state = "idle"
            detail = "由 macOS 请求日历完整访问权限，本步骤不会读取日程。"
        case "denied":
            state = "denied"
            detail = "尚未获得日历权限。稍后可在连接器中重新检查。"
        default:
            state = "unavailable"
            detail = "当前无法获得日历权限。"
        }
        return ["id": "calendar", "route": "eventkit", "name": "Apple 日历", "nameEN": "Apple Calendar",
                "state": state, "permission": permission, "detail": detail]
    }

    private func item(_ id: String) -> [String: String] {
        guard let app = apps[id] else {
            return ["id": id, "state": "unavailable", "name": id, "nameEN": id,
                    "route": "", "detail": "当前安装中此连接不可用。"]
        }
        let direct = cloud.route(app).direct != nil
        let state: String, detail: String
        if cloud.busy == id {
            state = "authorizing"
            detail = "正在检查连接。"
        } else if cloud.pending.contains(id) {
            state = "pending"
            detail = "请在浏览器中完成授权，再到连接器检查。"
        } else if cloud.connected.contains(id) {
            state = "connected"
            detail = "本机已连接，此步骤不会读取或保存内容。"
        } else if cloud.queued.contains(id) {
            state = "queued"
            detail = "已保存选择，请在连接器中完成授权。"
        } else {
            state = "idle"
            if direct { detail = "稍后在连接器中直接授权。" }
            else if id == "gmail" { detail = "通过 Composio 授权，可能要求完整邮箱访问权。" }
            else { detail = "通过 Composio 授权，可能要求写入权限，请核对范围。" }
        }
        return ["id": id, "state": state, "name": app.name, "nameEN": app.name,
                "route": direct ? "direct" : "composio", "detail": detail]
    }

    private func result(for selection: [String], permission: String) -> [String: Any] {
        let items = [calendar(permission)] + Self.sources.dropFirst().map(item)
        let connected = items.filter { $0["state"] == "connected" }.compactMap { $0["id"] }
        let pending = items.filter { $0["state"] == "pending" }.compactMap { $0["id"] }
        let busy = cloud.busy.map { Self.sources.contains($0) ? $0 : "other" } ?? ""
        return ["items": items, "connected": connected, "pending": pending,
                "queued": cloud.queued.filter { apps[$0] != nil },
                "busy": busy, "done": selection.allSatisfy(connected.contains)]
    }
}
