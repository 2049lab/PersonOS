import SwiftUI

struct CloudDetail: View {
    let app: CloudApp
    @ObservedObject var cloud: CloudConnections
    @State private var lines: [String]?
    @State private var remove = false
    @State private var showSayverSync = false
    @State private var options: [CloudOption] = []
    @State private var selected: String?

    private var active: CloudApp { cloud.route(app) }
    private var scope: String {
        let app = active
        let use = app.preview.map { "连接后，可按需预览\($0)。" } ?? "目前仅支持连接账号和检查授权。"
        if app.direct != nil {
            switch app.slug {
            case "sayver":
                if linked { return "已直连 Sayver 测试环境（SIT）。手机授权记录显示「\(app.consentName ?? app.name)」。PersonOS 只读事件和待办，不读取音频或逐字稿。" }
                return "用 iPhone 相机扫描浏览器中的二维码，在已登录 SIT 的 Sayver 中确认。SIT 授权页显示「\(app.consentName ?? app.name)」，实际由 PersonOS 发起。仅在两端核对码一致时允许读取。"
            case "jira", "confluence":
                return use + "通过 Atlassian 直连，Jira 和 Confluence 共用登录，分别启用。"
            case "todoist":
                return use + "Todoist 授权包含写入权限。PersonOS 只读取项目列表。"
            case "monday":
                return use + "直接连接 monday.com，首次使用可能需要工作区管理员批准。"
            default:
                return use + "直接连接 \(app.name)，请在浏览器中核对权限。"
            }
        }
        if app.slug == "todoist" {
            return use + "当前由 Composio 处理。改用直连时，Todoist 会要求读写权限，PersonOS 只读取项目列表。"
        }
        if app.slug == "googlesuper" {
            return use + "由 Composio 处理。Google Super 还可能要求完整邮箱、云盘和日历权限，请核对授权范围。"
        }
        let warning = app.slug == "gmail" ? "授权范围可能包括完整邮箱访问权。" : "部分应用可能要求写入权限。"
        return use + "由 Composio 处理授权和请求。" + warning
    }

    private var linked: Bool { cloud.connected.contains(app.slug) }
    private var waiting: Bool { cloud.pending.contains(app.slug) }
    private var working: Bool { cloud.busy == app.slug }

    private var guidance: String {
        if !linked {
            if app.slug == "sayver" { return "只读事件和待办，无法访问音频或逐字稿。" }
            return app.direct != nil ? "请在浏览器中完成授权。" : "首次连接需先登录 Composio，再授权应用。完成后请回到这里。"
        }
        guard app.preview != nil else { return "已授权。此应用暂不提供预览。" }
        return "打开预览查看所选内容。预览不会自动保存到时间线。"
    }

    var body: some View {
        if app.slug == "sayver", SayverSyncSettings.installed {
            POSFormGroup {
                POSFormRow(title: "正式环境 · 本机同步", icon: "arrow.triangle.2.circlepath") {
                    Button("同步设置") { showSayverSync = true }.buttonStyle(POSChoice())
                }
            }.sheet(isPresented: $showSayverSync) {
                SayverSyncSettings { showSayverSync = false }
            }
            Text("云端预览 · 测试环境").font(.posControl).foregroundStyle(Color.muted)
        }
        Text(scope).font(.posReading).foregroundStyle(Color.hint)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
        POSFormGroup {
            POSFormRow(title: linked ? "已连接" : waiting ? "等待浏览器授权" : "未连接", icon: "link") {
                if working {
                    ProgressView().controlSize(.small)
                    Button("取消") { cloud.cancel() }.buttonStyle(POSChoice())
                } else if linked {
                    Button("移除本机连接") { remove = true }.buttonStyle(POSChoice())
                    Button("检查连接") { check() }.buttonStyle(POSChoice())
                } else {
                    if let host = app.direct, cloud.logins.contains(host), !cloud.sharesLogin(app) {
                        Button("清除登录") { remove = true }.buttonStyle(POSChoice())
                    }
                    if waiting { Button("重新授权") { cloud.request(app, .connect) }.buttonStyle(POSChoice()) }
                    Button(waiting ? "检查授权" : "连接") {
                        if waiting { check() } else { cloud.request(app, .connect) }
                    }.buttonStyle(POSChoice(primary: true))
                }
            }
            if cloud.legacy.contains(app.slug) {
                POSFormRow(title: "当前通过 Composio 连接", icon: "cloud") {
                    Button("改用直连") {
                        clearPreview()
                        cloud.request(app, .connect)
                    }.buttonStyle(POSChoice()).disabled(working)
                }
            }
            if linked, let preview = active.preview {
                if !options.isEmpty {
                    POSFormRow(title: app.slug == "typeform" ? "账号" : "站点", icon: "building.2") {
                        Picker("请选择", selection: $selected) {
                            Text("请选择").tag(nil as String?)
                            ForEach(options) { option in
                                Text(verbatim: option.name).tag(Optional(option.id))
                            }
                        }.labelsHidden().frame(maxWidth: 255)
                            .onChange(of: selected) { _, _ in lines = nil }.disabled(working)
                    }
                }
                POSFormRow(title: preview, icon: "eye") {
                    Button("预览") {
                        lines = nil
                        cloud.request(app, .preview, selection: selected, choose: {
                            options = $0
                            selected = nil
                        }, show: { lines = $0 })
                    }.buttonStyle(POSChoice(primary: true)).disabled(working || (!options.isEmpty && selected == nil))
                }
            }
        }.disabled(cloud.busy != nil && !working)
        .alert("移除这台 Mac 上的连接？", isPresented: $remove) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { clearPreview(); cloud.forget(app) }
        } message: {
            if active.direct == nil {
                Text("PersonOS 将停止使用此应用。要完全撤销授权，请在 Composio 和来源应用中解除绑定。")
            } else if cloud.sharesLogin(app) {
                Text("其他应用仍在使用此 Atlassian 登录，本机将保留登录信息。")
            } else if app.slug == "sayver" {
                Text("将删除本机登录信息。要撤销授权，请在 Sayver 的「设置 → 账号 → 外部助手授权」中核对本次「\(app.consentName ?? app.name)」记录后撤销。")
            } else {
                Text("将删除本机登录信息。可在来源应用中撤销授权。")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if waiting && cloud.busy == nil { check() }
        }
        // Opening a browser for sign-in locks PersonOS and dismisses this sheet.
        .onDisappear { if working && !cloud.authorizing { cloud.cancel() } }
        if let lines, linked {
            if lines.isEmpty {
                Text(app.slug == "sayver" ? "暂无未完成的录音待办。" : "查询成功，暂无可展示的标题。")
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
        Text(guidance).font(.posControl).foregroundStyle(Color.muted)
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
