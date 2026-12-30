import SwiftUI

struct CloudAccessView: View {
    @ObservedObject var cloud: PersonCloud
    @State private var password = ""
    @State private var logout = false
    @State private var revoke: CloudRevocation?

    var body: some View {
        List {
            Section(String(localized: "云端账号")) {
                Text(verbatim: cloud.username).font(.headline)
                Text(verbatim: cloud.server).font(.subheadline).foregroundStyle(.secondary)
                Button(String(localized: "退出此设备"), role: .destructive) { logout = true }
            }
            if let message = cloud.errorMessage { Text(verbatim: message).foregroundStyle(.secondary) }
            Section(String(localized: "敏感资料")) {
                if CloudDevice.supported {
                    if cloud.enrolled { Label(String(localized: "此设备已登记"), systemImage: "checkmark.shield") }
                    DisclosureGroup(cloud.enrolled ? String(localized: "重新登记") : String(localized: "登记此设备")) {
                        SecureField(String(localized: "当前云端账号密码"), text: $password).textContentType(.password)
                        Button(String(localized: "确认登记")) {
                            Task {
                                _ = await cloud.enroll(password: password)
                                password = ""
                            }
                        }.disabled(password.isEmpty)
                    }
                } else { Text(String(localized: "请使用支持安全隔区的设备审批 L2 和 L3 资料。")).foregroundStyle(.secondary) }
            }
            Section(String(localized: "有效授权")) {
                if cloud.grants.isEmpty { Text(String(localized: "无有效授权")).foregroundStyle(.secondary) }
                ForEach(cloud.grants) { item in
                    let expiry = cloudTime(item.expiresAt)
                    revocable(.grant(item), name: item.caller, detail: String(localized: "\(item.purpose) · 到期 \(expiry)"))
                }
            }
            if !cloud.deliveries.isEmpty {
                Section(String(localized: "最近领取")) {
                    ForEach(cloud.deliveries) { event in
                        DisclosureGroup {
                            Text(verbatim: event.detail)
                            ForEach(event.recordIds, id: \.self) { id in
                                let shortID = String(id.suffix(8))
                                Text(verbatim: cloud.record(id)?.title ?? String(localized: "已删除 · \(shortID)"))
                                    .foregroundStyle(.secondary)
                            }
                            if let sessionID = event.sessionId {
                                Text(String(localized: "会话  \(sessionID)")).font(.caption).foregroundStyle(.secondary)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: event.caller).fontWeight(.medium)
                                Text(cloudTime(event.createdAt)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            Section(String(localized: "进行中的会话")) {
                if cloud.sessions.isEmpty { Text(String(localized: "无进行中的会话")).foregroundStyle(.secondary) }
                ForEach(cloud.sessions) { item in
                    let agent = cloud.credentials.first { $0.id == item.principal_id }
                    revocable(.session(item), name: agent?.label ?? item.label, detail: item.label + " · " + item.host_session_id)
                }
            }
            Section(String(localized: "已连接的应用与其他设备")) {
                if cloud.credentials.isEmpty { Text(String(localized: "无其他连接")).foregroundStyle(.secondary) }
                ForEach(cloud.credentials) { item in
                    let date = Date(timeIntervalSince1970: item.created_at).formatted(date: .abbreviated, time: .shortened)
                    let type = item.role == "owner" ? String(localized: "登录设备") : String(localized: "应用")
                    revocable(.credential(item), name: item.label, detail: "\(type) · \(date) · \(item.id.suffix(8))")
                }
            }
        }
        .task { await cloud.loadAccess() }
        .onDisappear { password = "" }
        .disabled(cloud.busy)
        .alert(String(localized: "退出此设备的云端登录？"), isPresented: $logout) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "退出"), role: .destructive) { Task { await cloud.logout() } }
        } message: { Text(String(localized: "将撤销此设备的云端通知登记，清除本机登录和设备确认密钥。云端资料会保留。本机加密草稿将保留至同一账号再次登录。")) }
        .alert(revoke?.action ?? "", isPresented: Binding(
            get: { revoke != nil }, set: { if !$0 { revoke = nil } }
        ), presenting: revoke) { item in
            Button(String(localized: "取消"), role: .cancel) {}
            Button(item.action, role: .destructive) { Task { await cloud.revoke(item) } }
        } message: { _ in Text(String(localized: "停止后续读取。对方已领取的副本无法收回。")) }
    }

    private func revocable(_ item: CloudRevocation, name: String, detail: String) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).fontWeight(.medium)
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(item.action, role: .destructive) { revoke = item }
                .buttonStyle(.borderless).fixedSize()
        }.padding(.vertical, 5)
    }
}
