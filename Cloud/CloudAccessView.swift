import SwiftUI

struct CloudAccessView: View {
    @ObservedObject var cloud: PersonCloud
    @State private var password = ""
    @State private var logout = false
    @State private var revoke: CloudRevocation?

    var body: some View {
        List {
            Section("云端账号") {
                Text(verbatim: cloud.username).font(.headline)
                Text(verbatim: cloud.server).font(.subheadline).foregroundStyle(.secondary)
                Button("退出此设备", role: .destructive) { logout = true }
            }
            if let message = cloud.errorMessage { Text(verbatim: message).foregroundStyle(.secondary) }
            Section("敏感资料") {
                if CloudDevice.supported {
                    if cloud.enrolled { Label("此设备已登记", systemImage: "checkmark.shield") }
                    DisclosureGroup(cloud.enrolled ? "重新登记" : "登记此设备") {
                        SecureField("当前云端账号密码", text: $password).textContentType(.password)
                        Button("确认登记") {
                            Task {
                                _ = await cloud.enroll(password: password)
                                password = ""
                            }
                        }.disabled(password.isEmpty)
                    }
                } else { Text("请使用支持安全隔区的设备审批 L2 和 L3 资料。").foregroundStyle(.secondary) }
            }
            Section("有效授权") {
                if cloud.grants.isEmpty { Text("无有效授权").foregroundStyle(.secondary) }
                ForEach(cloud.grants) { item in
                    revocable(.grant(item), name: item.caller, detail: item.purpose + " · 到期 " + cloudTime(item.expiresAt))
                }
            }
            if !cloud.deliveries.isEmpty {
                Section("最近领取") {
                    ForEach(cloud.deliveries) { event in
                        DisclosureGroup {
                            Text(verbatim: event.detail)
                            ForEach(event.recordIds, id: \.self) { id in
                                Text(verbatim: cloud.record(id)?.title ?? "已删除 · " + String(id.suffix(8)))
                                    .foregroundStyle(.secondary)
                            }
                            if let sessionID = event.sessionId {
                                Text("会话  \(sessionID)").font(.caption).foregroundStyle(.secondary)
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
            Section("进行中的会话") {
                if cloud.sessions.isEmpty { Text("无进行中的会话").foregroundStyle(.secondary) }
                ForEach(cloud.sessions) { item in
                    let agent = cloud.credentials.first { $0.id == item.principal_id }
                    revocable(.session(item), name: agent?.label ?? item.label, detail: item.label + " · " + item.host_session_id)
                }
            }
            Section("已连接的应用与其他设备") {
                if cloud.credentials.isEmpty { Text("无其他连接").foregroundStyle(.secondary) }
                ForEach(cloud.credentials) { item in
                    let date = Date(timeIntervalSince1970: item.created_at).formatted(date: .abbreviated, time: .shortened)
                    let type = item.role == "owner" ? "登录设备" : "应用"
                    revocable(.credential(item), name: item.label, detail: "\(type) · \(date) · \(item.id.suffix(8))")
                }
            }
        }
        .task { await cloud.loadAccess() }
        .onDisappear { password = "" }
        .disabled(cloud.busy)
        .alert("退出此设备的云端登录？", isPresented: $logout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { Task { await cloud.logout() } }
        } message: { Text("将撤销此设备的云端通知登记，清除本机登录和设备确认密钥。云端资料会保留。本机加密草稿将保留至同一账号再次登录。") }
        .alert(revoke?.action ?? "", isPresented: Binding(
            get: { revoke != nil }, set: { if !$0 { revoke = nil } }
        ), presenting: revoke) { item in
            Button("取消", role: .cancel) {}
            Button(item.action, role: .destructive) { Task { await cloud.revoke(item) } }
        } message: { _ in Text("停止后续读取。对方已领取的副本无法收回。") }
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
