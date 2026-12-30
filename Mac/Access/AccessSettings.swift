import AppKit
import CoreImage
import SwiftUI

/// Match the CLI's stdio setup without opening Terminal or changing the user's AI client.
enum MCPSetup {
    static var python: String {
        if let root = Bundle.main.resourceURL {
            let interpreter = root.appendingPathComponent("Runtime/Archive/bin/python3.11")
            if FileManager.default.isExecutableFile(atPath: interpreter.path) { return interpreter.path }
        }
        return "/usr/bin/python3"
    }

    static func configuration(script: URL, vscode: Bool, identity: AgentIdentity? = nil) throws -> String {
        guard !Library.separateInstall else { throw LocalFailure(String(localized: "独立资料库不提供 MCP 接入。")) }
        var arguments = ["-IB", script.path, "mcp"]
        if let identity { arguments += ["--credential-env", identity.variable] }
        var options: [String: Any] = ["command": python, "args": arguments]
        if vscode { options["type"] = "stdio" }
        let value = [vscode ? "servers" : "mcpServers": ["personos_local": options]]
        let data = try JSONSerialization.data(withJSONObject: value,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}

struct ApprovalStyleRow: View {
    @ObservedObject var access: LocalAccess

    var body: some View {
        POSFormRow(title: String(localized: "读取申请提醒"), icon: "bell") {
            POSSegments(labels: [String(localized: "灵动岛"), String(localized: "通知")], selected: access.reminderStyle == .island ? 0 : 1,
                        width: 96, onPaper: true) { access.setReminderStyle($0 == 0 ? .island : .notification) }
        }
    }
}

struct AccessSettings: View {
    @ObservedObject var access: LocalAccess
    @ObservedObject var cloud: PersonCloud
    @ObservedObject var apple: PersonAppleSync
    @State private var showingSetup = false
    @State private var showingApple = false
    @State private var showingCloud = false

    var body: some View {
        if Library.separateInstall {
            Label(String(localized: "独立资料库不接入 AI 客户端、个人主机、其他设备或云端同步。"), systemImage: "lock")
                .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        } else {
            connections
        }
    }

    private var connections: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            POSFormGroup {
                VStack(alignment: .leading, spacing: 0) {
                    POSFormRow(title: String(localized: "允许本机 AI 申请读取"), icon: "checkmark.shield") {
                        Toggle(String(localized: "允许本机 AI 申请读取"), isOn: Binding(get: { access.enabled }, set: access.setEnabled))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                    }
                    Text(String(localized: "关闭后，待审批申请和限时授权会结束。凭据和免确认读取设置会保留。"))
                        .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, POS.posSpace32).padding(.bottom, POS.posSpace12)
                }
                if !access.issue.isEmpty {
                    HStack(spacing: POS.posSpace12) {
                        Text(access.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(String(localized: "重试")) { access.start() }.buttonStyle(POSChoice()).fixedSize()
                    }.padding(.vertical, POS.posSpace12)
                }
                POSNavigationRow(title: String(localized: "接入 AI 客户端"), icon: "puzzlepiece.extension",
                                 value: AgentSetupMethod.allCases.map(\.title).joined(separator: " · ")) {
                    showingSetup = true
                }
            }
            AgentTrustSettings(access: access)
            DeviceSettings(host: access.personalHost, phone: access.phone)
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                POSFormGroup {
                    if cloud.offersHostedLibrary {
                        let account = cloud.signedIn ? cloud.username : String(localized: "未连接")
                        POSNavigationRow(title: String(localized: "自建资料库"), icon: "icloud", value: account) {
                            showingCloud = true
                        }.lineLimit(2).truncationMode(.middle).help(account)
                    }
                    POSNavigationRow(title: String(localized: "iCloud 同步"), icon: "arrow.triangle.2.circlepath.icloud", value: apple.status) {
                        showingApple = true
                    }.lineLimit(2).truncationMode(.middle).help(apple.status)
                }
                Text(String(localized: "局域网配对无需 iCloud。仅同步你主动加入的文字。"))
                    .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, POS.posSpace16)
            }
        }.sheet(isPresented: $showingSetup) {
            AgentClientSetup(access: access)
        }.sheet(isPresented: $showingCloud) {
            PersonCloudView(cloud: cloud).frame(width: 640, height: 620)
        }.sheet(isPresented: $showingApple) {
            PersonAppleSyncView(sync: apple).frame(width: 640, height: 620)
        }
    }
}

private enum AgentSetupMethod: Int, CaseIterable {
    case mcp, plugin, a2a

    var title: String {
        switch self {
        case .mcp: "MCP"
        case .plugin: String(localized: "插件")
        case .a2a: "A2A"
        }
    }

    var instructions: String {
        switch self {
        case .mcp: String(localized: "将配置合并到 AI 客户端的 MCP 设置，保留已有服务。")
        case .plugin: String(localized: "在「连接器」安装插件并同步后，无需重复配置。只需授权读取时，可单独运行安装命令并重新打开会话。")
        case .a2a: String(localized: "在终端运行命令以启动本机服务。客户端需使用相同的访问令牌。")
        }
    }
}

struct AgentClientSetup: View {
    @ObservedObject var access: LocalAccess
    @Environment(\.dismiss) private var dismiss
    @State private var copied = ""
    @State private var method = AgentSetupMethod.plugin
    @State private var pluginHost = 0
    @State private var format = 0
    @State private var credentialID: String?
    @State private var preview = false
    @State private var copyFailed = false
    private var credential: AgentIdentity? { access.identities.first { $0.id == credentialID } }

    private var folder: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Connectors")
    }

    private var script: URL { folder.appendingPathComponent("plugins/personos-local/personos.py") }
    private var launcher: String { quote(MCPSetup.python) + " -IB " + quote(script.path) }
    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private var setup: String? {
        guard !Library.separateInstall else { return nil }
        switch method {
        case .plugin:
            let installer = folder.deletingLastPathComponent().appendingPathComponent("AgentPlugins/plugin.py")
            return "/usr/bin/python3 -IB " + quote(installer.path) + (pluginHost == 0 ? " codex" : " claude") + " install"
        case .a2a: return "export PERSONOS_A2A_TOKEN=\"$(/usr/bin/openssl rand -hex 32)\"\n" + launcher + " a2a"
        case .mcp: return try? MCPSetup.configuration(script: script, vscode: format == 1, identity: credential)
        }
    }

    private func copy(_ value: String) {
        let paste = NSPasteboard.general
        paste.clearContents()
        copyFailed = !paste.setString(value, forType: .string)
        copied = copyFailed ? "" : value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(String(localized: "接入 AI 客户端")).font(.posSection)
                Spacer()
                Button(String(localized: "完成")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
            }
            HStack(spacing: POS.posSpace12) {
                POSSegments(labels: AgentSetupMethod.allCases.map(\.title), selected: method.rawValue, width: 80, onPaper: true) {
                    method = AgentSetupMethod.allCases[$0]
                    preview = false
                }
                Spacer(minLength: 0)
                Button(String(localized: "接入说明")) {
                    NSWorkspace.shared.open(folder.appendingPathComponent("README.md"))
                }.buttonStyle(POSChoice())
            }
            if method != .a2a {
                POSFormGroup {
                    if method == .mcp {
                        let options = [String(localized: "通用 JSON"), "VS Code"]
                        POSFormRow(title: String(localized: "配置格式"), icon: "doc.text") {
                            POSValueMenu(label: String(localized: "配置格式"), choices: options, current: options[format]) { format = $0 }
                        }
                        if !access.identities.isEmpty { identityMenu }
                    } else {
                        let hosts = ["Codex", "Claude Code"]
                        POSFormRow(title: String(localized: "客户端"), icon: "app") {
                            POSValueMenu(label: String(localized: "客户端"), choices: hosts, current: hosts[pluginHost]) { pluginHost = $0 }
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                Text(method.instructions)
                if method == .mcp, let credential {
                    Text(verbatim: String(localized: "仅复制变量名。请向该 MCP 进程单独注入 \(credential.variable)，值为已保存的专用凭据。"))
                } else if method == .plugin, pluginHost == 0, !access.identities.isEmpty {
                    Text(String(localized: "可向 Codex 插件单独注入 PERSONOS_CODEX_TOKEN，用于限时重读已选摘录。"))
                }
            }.foregroundStyle(Color.hint).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let setup {
                actions(setup)
            } else {
                Text(String(localized: "配置生成失败。可在「接入说明」查看终端命令。")).foregroundStyle(POS.posTextWarning)
            }
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 460).background(POS.posSurfacePaper)
        .onChange(of: setup) { _, _ in copyFailed = false; copied = "" }
        .task(id: copied) {
            guard !copied.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(2)); copied = "" } catch { return }
        }
    }

    private var identityMenu: some View {
        let identities = access.identities
        let options = [String(localized: "不使用凭据")] + identities.map { identity in
            // The menu has an intrinsic width. Keep the distinguishing ID visible even for wide names.
            let name = identity.name.count > 7 ? String(identity.name.prefix(7)) + "…" : identity.name
            return name + " · " + String(identity.id.prefix(8))
        }
        let selected = identities.firstIndex { $0.id == credentialID }.map { $0 + 1 } ?? 0
        return POSFormRow(title: String(localized: "本机身份"), icon: "key") {
            POSValueMenu(label: String(localized: "本机身份"), choices: options, current: options[selected]) { index in
                credentialID = index == 0 ? nil : identities[index - 1].id
            }.help(credential?.label ?? options[0])
        }
    }

    @ViewBuilder private func actions(_ setup: String) -> some View {
        HStack(spacing: POS.posSpace12) {
            Button { preview.toggle() } label: {
                HStack(spacing: POS.posSpace4) {
                    Text(preview ? String(localized: "收起") : method == .mcp ? String(localized: "预览配置") : String(localized: "查看命令"))
                    Image(systemName: preview ? "chevron.up" : "chevron.down").font(.posMeta)
                }
            }.buttonStyle(.plain).foregroundStyle(Color.hint)
            Spacer(minLength: 0)
            Button { copy(setup) } label: {
                Label(copied == setup ? String(localized: "已复制") : method == .mcp ? String(localized: "复制配置") : String(localized: "复制命令"),
                      systemImage: copied == setup ? "checkmark" : "doc.on.doc")
            }.buttonStyle(POSChoice(primary: true))
        }
        if preview || copyFailed {
            ScrollView {
                Text(verbatim: setup).font(.posMeta.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
            .frame(height: POS.posLeadingMeta * 8).padding(POS.posSpace12)
            .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
            if copyFailed { Text(String(localized: "无法访问剪贴板，请手动复制。")).foregroundStyle(POS.posTextWarning) }
        }
    }
}

private struct DeviceSettings: View {
    let host: PersonalHostGateway
    @ObservedObject var phone: MacPhoneLink
    @State private var confirming = false
    @State private var failure = ""
    @State private var showingCode = false
    private var issue: String { failure.isEmpty ? phone.issue : failure }
    private var offline: Bool { phone.paired && !phone.online }

    var body: some View {
        POSFormGroup {
            PersonalHostRow(personalHost: host)
            phoneConnection
            if phone.paired {
                RemoteSettings(phone: phone, relay: phone.relay)
            }
        }
        .alert(String(localized: "解除与 iPhone 的配对？"), isPresented: $confirming) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "解除配对"), role: .destructive) {
                do { try phone.revoke() } catch { failure = error.localizedDescription }
            }
        }
        .onChange(of: phone.code) { _, value in showingCode = value != nil }
        .sheet(isPresented: $showingCode, onDismiss: { if phone.code != nil { phone.cancelPairing() } }) {
            if let code = phone.code {
                VStack(spacing: POS.posSpace16) {
                    Text(String(localized: "用 iPhone 扫码配对")).font(.posSection)
                    if let image = qr(code) {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 232, height: 232)
                    } else { Text(String(localized: "无法显示配对码")) }
                    Text(String(localized: "两台设备需在同一局域网。配对后自动双向同步手记文字，应用锁定时也可同步。浏览其他资料和审批申请需解锁 Mac。"))
                    Text(String(localized: "仅限本人扫码，2 分钟内有效。")).foregroundStyle(Color.hint)
                    Button(String(localized: "取消")) { phone.cancelPairing() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                }.padding(POS.posSpace28).frame(width: 410).background(POS.posSurfacePaper)
            }
        }
        .onDisappear { if phone.code != nil { phone.cancelPairing() } }
    }

    private var phoneConnection: some View {
        VStack(alignment: .leading, spacing: 0) {
            POSFormRow(title: String(localized: "iPhone 直连"), icon: "iphone") {
                if phone.paired {
                    if phone.online { Text(String(localized: "已配对")).foregroundStyle(Color.hint) }
                    Button(String(localized: "解除配对")) { confirming = true }.buttonStyle(POSChoice()).fixedSize()
                } else {
                    Button(String(localized: "配对 iPhone")) {
                        failure = ""
                        Task { await phone.beginPairing() }
                    }.buttonStyle(POSChoice()).disabled(phone.busy)
                }
            }
            if offline || !issue.isEmpty {
                HStack(spacing: POS.posSpace12) {
                    VStack(alignment: .leading, spacing: POS.posSpace4) {
                        if offline { Text(String(localized: "未连接")).foregroundStyle(Color.hint) }
                        if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
                    }.font(.posControl).fixedSize(horizontal: false, vertical: true)
                    if offline {
                        Spacer(minLength: 0)
                        Button(String(localized: "重试")) { phone.resume() }.buttonStyle(POSChoice()).fixedSize().disabled(phone.busy)
                    }
                }.padding(.leading, POS.posSpace32).padding(.bottom, POS.posSpace12)
            }
        }
    }

    private func qr(_ code: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator",
                                    parameters: ["inputMessage": Data(code.utf8), "inputCorrectionLevel": "M"]),
              let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}
