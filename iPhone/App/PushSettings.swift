import SwiftUI

struct PushSettings: View {
    @EnvironmentObject private var push: ApprovalPush
    @Environment(\.openURL) private var openURL
    @State private var changing = false
    let mac: LinkedMac

    var body: some View {
        Section {
            if let relay = mac.relay {
                LabeledContent("跨网络连接", value: URL(string: relay.server)?.host() ?? "已配置")
                Toggle("审批通知", isOn: Binding(get: { push.enabled(for: mac) }, set: setEnabled))
                    .disabled(changing || push.registration == .stopping)
                status
            } else {
                Label("尚未配置中继", systemImage: "point.3.connected.trianglepath.dotted")
            }
        } header: {
            PhoneSectionTitle(text: "跨网络与通知")
        } footer: {
            if mac.relay == nil {
                Text("要通过中继连接或接收通知，请先在 Mac 上开启「跨网络连接」，再让两台设备在同一局域网连接一次。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("开启后将 Apple 推送标识交给中继。通知不含资料和申请内容。允许读取仍需在 App 内核对和验证身份。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch push.registration {
        case .off:
            EmptyView()
        case .starting:
            ProgressView("正在注册通知")
        case .ready:
            Label("已注册", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .stopping:
            ProgressView("正在撤销通知")
        case .denied:
            Button("前往系统设置允许通知") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
        case .retry(let reason):
            Text(verbatim: reason).font(.callout).foregroundStyle(.secondary)
            Button("重试") {
                Task { await push.reconcile(mac, retry: true) }
            }.disabled(changing)
        }
    }

    private func setEnabled(_ enabled: Bool) {
        changing = true
        Task {
            defer { changing = false }
            if enabled { await push.enable(mac) }
            else { await push.disable(mac) }
        }
    }
}

struct CloudPushSettings: View {
    @EnvironmentObject private var cloud: PersonCloud
    @EnvironmentObject private var push: ApprovalPush
    @Environment(\.openURL) private var openURL
    @State private var changing = false

    var body: some View {
        Section {
            if let scope = cloud.pushScope {
                Toggle("云端审批通知", isOn: Binding(get: { cloud.pushEnabled }, set: setEnabled))
                    .disabled(changing || cloud.pushRemovalPending || push.cloudRegistration == .stopping)
                status
                    .task(id: scope) {
                        guard cloud.pushEnabled, cloud.pushStatus == nil, push.cloudRegistration == .ready else { return }
                        _ = try? await cloud.refreshPushStatus(scope: scope)
                    }
            } else {
                Text("请重新登录云端账号，再开启审批通知。").foregroundStyle(.secondary)
            }
        } header: {
            PhoneSectionTitle(text: "PersonOS 云")
        } footer: {
            if let host = URL(string: cloud.server)?.host() {
                Text("开启后，会将 Apple 推送标识登记到 \(host) 的 \(cloud.username) 账号。通知不含资料正文。打开后需解锁并核对申请。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if push.cloudRegistration == .stopping {
            ProgressView("正在撤销云端通知")
        } else if cloud.pushRemovalPending {
            Text("已在本机停用。云端尚未确认撤销，期间仍可能收到提醒。联网后会自动重试。")
                .font(.callout).foregroundStyle(.secondary)
            Button("重试撤销") { setEnabled(false) }.disabled(changing)
        } else {
            switch push.cloudRegistration {
            case .starting:
                ProgressView("正在登记云端通知")
            case .ready:
                if cloud.pushEnabled {
                    Text(cloud.pushStatus?.summary ?? "已登记，尚未确认推送服务状态。")
                        .font(.callout).foregroundStyle(.secondary)
                    if cloud.pushStatus?.available != true || cloud.pushStatus?.registered != true {
                        retry
                    }
                }
            case .denied:
                Button("前往系统设置允许通知") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
            case .retry(let reason):
                if cloud.pushEnabled {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                    retry
                } else if cloud.pushStatus == nil {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                }
            case .off, .stopping:
                EmptyView()
            }
        }
    }

    private var retry: some View {
        Button("重新登记") { Task { await push.reconcileCloud(cloud, retry: true) } }.disabled(changing)
    }

    private func setEnabled(_ enabled: Bool) {
        changing = true
        Task {
            defer { changing = false }
            if enabled { await push.enableCloud(cloud) }
            else { await push.disableCloud(cloud) }
        }
    }
}
