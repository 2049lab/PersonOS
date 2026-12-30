import SwiftUI

/// Keep existing authorizations reachable without advertising them as collection sources.
struct CloudAccountMenu: View {
    @ObservedObject var cloud: CloudConnections
    @State private var showSync = false
    @State private var selected: CloudApp?
    @State private var logout: String?

    var body: some View {
        let accounts = cloud.managedApps
        if !accounts.isEmpty || !cloud.logins.isEmpty || SayverSyncSettings.installed {
            Menu(String(localized: "管理云账号")) {
                if SayverSyncSettings.installed {
                    Button(String(localized: "Sayver 同步设置")) { showSync = true }
                }
                ForEach(accounts) { app in
                    Button(cloud.pending.contains(app.slug) ? String(localized: "\(app.name)（待授权）") : app.name) {
                        cloud.clearIssue()
                        selected = app
                    }
                }
                if !accounts.isEmpty && !cloud.logins.isEmpty { Divider() }
                if cloud.logins.contains("composio") {
                    Button(String(localized: "退出 Composio")) { logout = "composio" }.disabled(cloud.busy != nil)
                }
                ForEach(cloud.unusedLogins, id: \.self) { host in
                    Button(String(localized: "清除 \(host) 登录")) { logout = host }.disabled(cloud.busy != nil)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize()
            .font(.posControl).foregroundStyle(Color.hint)
            .sheet(isPresented: $showSync) { SayverSyncSettings { showSync = false } }
            .sheet(item: $selected) { app in
                CloudDetail(app: app, cloud: cloud).preferredColorScheme(.light)
            }
            .alert(String(localized: "清除这台 Mac 上的登录信息？"), isPresented: Binding(
                get: { logout != nil }, set: { if !$0 { logout = nil } }
            ), presenting: logout) { host in
                Button(String(localized: "取消"), role: .cancel) {}
                Button(String(localized: "清除"), role: .destructive) { cloud.signOut(host) }
            } message: { host in
                if host == "composio" {
                    Text(String(localized: "将清除 Composio 登录信息和关联列表，直连应用不受影响。可在来源应用中撤销授权。"))
                } else {
                    Text(String(localized: "将清除 \(host) 的本机登录信息。可在来源应用中撤销授权。"))
                }
            }
        }
    }
}

private struct CloudDetail: View {
    @Environment(\.dismiss) private var dismiss
    let app: CloudApp
    @ObservedObject var cloud: CloudConnections
    @State private var lines: [String]?
    @State private var remove = false
    @State private var options: [CloudOption] = []
    @State private var selected: String?

    private var active: CloudApp { cloud.route(app) }
    private var linked: Bool { cloud.connected.contains(app.slug) }
    private var waiting: Bool { cloud.pending.contains(app.slug) }
    private var working: Bool { cloud.busy == app.slug }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            HStack(spacing: POS.posSpace12) {
                AppIcon(logo: AppIcon.image(at: "CloudApps/Icons/\(app.slug).png"), symbol: "cloud",
                        size: POS.posSizeHeader, scale: app.slug == "sayver" ? 1 : 0.64)
                Text(app.name).font(.posPage)
                Spacer()
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            account
        }
        .padding(POS.posSpace24).frame(width: 520, alignment: .leading)
        .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
    }

    @ViewBuilder private var account: some View {
        if linked {
            let route = active.direct == nil ? "Composio" : String(localized: "直连")
            let preview = active.previewTitle ?? String(localized: "仅连接状态")
            Text(verbatim: "\(route) · \(preview)").font(.posReading).foregroundStyle(Color.hint)
                .fixedSize(horizontal: false, vertical: true)
        }
        POSFormGroup {
            POSFormRow(title: linked ? String(localized: "已连接") : waiting ? String(localized: "等待授权") : String(localized: "已断开"), icon: "link") {
                if working {
                    ProgressView().controlSize(.small)
                    Button(String(localized: "取消")) { cloud.cancel() }.buttonStyle(POSChoice())
                } else if linked || waiting {
                    Button(String(localized: "移除本机连接")) { remove = true }.buttonStyle(POSChoice())
                    Button(waiting ? String(localized: "检查授权") : String(localized: "检查连接")) { check() }.buttonStyle(POSChoice())
                }
            }
            if linked, let preview = active.previewTitle {
                if !options.isEmpty {
                    POSFormRow(title: app.slug == "typeform" ? String(localized: "账号") : String(localized: "站点"), icon: "building.2") {
                        Picker(String(localized: "请选择"), selection: $selected) {
                            Text(String(localized: "请选择")).tag(nil as String?)
                            ForEach(options) { option in
                                Text(verbatim: option.name).tag(Optional(option.id))
                            }
                        }.labelsHidden().frame(maxWidth: 255)
                            .onChange(of: selected) { _, _ in lines = nil }.disabled(working)
                    }
                }
                POSFormRow(title: preview, icon: "eye") {
                    Button(String(localized: "预览")) {
                        lines = nil
                        cloud.request(app, .preview, selection: selected, choose: {
                            options = $0
                            selected = nil
                        }, show: { lines = $0 })
                    }.buttonStyle(POSChoice(primary: true)).disabled(working || (!options.isEmpty && selected == nil))
                }
            }
        }.disabled(cloud.busy != nil && !working)
        .alert(String(localized: "移除这台 Mac 上的连接？"), isPresented: $remove) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "移除"), role: .destructive) {
                clearPreview()
                cloud.forget(app)
                if !linked && !waiting { dismiss() }
            }
        } message: {
            if active.direct == nil {
                Text(String(localized: "PersonOS 将停止使用此应用。要完全撤销授权，请在 Composio 和来源应用中解除绑定。"))
            } else if cloud.sharesLogin(app) {
                Text(String(localized: "其他应用仍在使用此 Atlassian 登录，本机将保留登录信息。"))
            } else if app.slug == "sayver" {
                Text(String(localized: "将删除本机登录信息。要撤销授权，请在 Sayver 的「设置 → 账号 → 外部助手授权」中核对本次授权的时间与权限，再撤销对应记录。"))
            } else {
                Text(String(localized: "将删除本机登录信息。可在来源应用中撤销授权。"))
            }
        }
        .onDisappear { if working { cloud.cancel() } }
        if let lines, linked {
            if lines.isEmpty {
                Text(app.slug == "sayver" ? String(localized: "暂无未完成的录音待办。") : String(localized: "查询成功，暂无可展示的标题。"))
                    .font(.posControl).foregroundStyle(Color.muted)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: POS.posSpace8) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).lineLimit(2).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.font(.posBody).frame(maxHeight: 190).scrollBounceBehavior(.basedOnSize)
            }
        }
        if !cloud.issue.isEmpty {
            Text(cloud.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
        }
        if linked && active.preview != nil {
            Text(String(localized: "预览不会自动发给模型。聊天首次读取前会请你确认。"))
                .font(.posControl).foregroundStyle(Color.muted)
        }
    }

    private func clearPreview() {
        lines = nil
        options = []
        selected = nil
    }

    private func check() {
        clearPreview()
        cloud.request(app, .check)
    }
}
