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
                        width: 82, onPaper: true) { access.setReminderStyle($0 == 0 ? .island : .notification) }
        }
    }
}

struct AccessSettings: View {
    @ObservedObject var access: LocalAccess
    @ObservedObject var cloud: PersonCloud
    @ObservedObject var apple: PersonAppleSync
    @State private var showingApple = false
    @State private var showingCloud = false
    @State private var copied = ""
    @State private var protocolName = 1
    @State private var pluginHost = 0
    @State private var format = 0
    @State private var credentialID: String?
    private var credential: AgentIdentity? { access.identities.first { $0.id == credentialID } }
    @State private var preview = false
    @State private var copyFailed = false

    private var folder: URL {
        (Bundle.main.resourceURL ?? Bundle.main.bundleURL).appendingPathComponent("Connectors")
    }

    private var script: URL { folder.appendingPathComponent("plugins/personos-local/personos.py") }
    private var launcher: String { quote(MCPSetup.python) + " -IB " + quote(script.path) }
    private func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private var setup: String? {
        switch protocolName {
        case 1:
            let installer = folder.deletingLastPathComponent().appendingPathComponent("AgentPlugins/plugin.py")
            return "/usr/bin/python3 -IB " + quote(installer.path) + (pluginHost == 0 ? " codex" : " claude") + " install"
        case 2: return "export PERSONOS_A2A_TOKEN=\"$(/usr/bin/openssl rand -hex 32)\"\n" + launcher + " a2a"
        default: return try? MCPSetup.configuration(script: script, vscode: format == 1, identity: credential)
        }
    }

    private func copy(_ value: String) {
        let paste = NSPasteboard.general
        paste.clearContents()
        copyFailed = !paste.setString(value, forType: .string)
        copied = copyFailed ? "" : value
    }

    @ViewBuilder private var setupControls: some View {
        if let setup {
            if protocolName == 0, !access.identities.isEmpty {
                let identities = access.identities
                let options = [String(localized: "不使用凭据")] + identities.map { String($0.name.prefix(16)) + " · " + String($0.id.prefix(8)) }
                let selected = identities.firstIndex(where: { $0.id == credentialID }).map { $0 + 1 } ?? 0
                HStack {
                    Text(String(localized: "本机身份")).font(.posControl)
                    POSValueMenu(label: String(localized: "本机身份"), choices: options, current: options[selected]) { index in
                        credentialID = index == 0 ? nil : identities[index - 1].id
                        copyFailed = false
                    }
                }
                if let credential {
                    Text(verbatim: String(localized: "仅复制变量名。请向该 MCP 进程单独注入 \(credential.variable)，值为已保存的专用凭据。"))
                        .font(.posMeta).foregroundStyle(Color.hint).textSelection(.enabled)
                }
            } else if protocolName == 1, pluginHost == 0, !access.identities.isEmpty {
                Text(String(localized: "可向 Codex 插件单独注入 PERSONOS_CODEX_TOKEN，用于限时重读已选摘录。"))
                    .font(.posMeta).foregroundStyle(Color.hint).textSelection(.enabled)
            }
            HStack {
                if protocolName == 0 {
                    let options = [String(localized: "通用 JSON"), "VS Code"]
                    POSValueMenu(label: String(localized: "配置格式"), choices: options, current: options[format]) {
                        format = $0
                        copyFailed = false
                    }
                } else if protocolName == 1 {
                    let hosts = ["Codex", "Claude Code"]
                    POSValueMenu(label: String(localized: "客户端"), choices: hosts, current: hosts[pluginHost]) {
                        pluginHost = $0
                        copyFailed = false
                    }
                }
                Button {
                    preview.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Text(preview ? String(localized: "收起") : protocolName == 0 ? String(localized: "预览配置") : String(localized: "查看命令"))
                        Image(systemName: preview ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                }.buttonStyle(.plain).foregroundStyle(Color.hint)
                Spacer()
                Button { copy(setup) } label: {
                    Label(copied == setup ? String(localized: "已复制") : protocolName == 0 ? String(localized: "复制配置") : String(localized: "复制命令"),
                          systemImage: copied == setup ? "checkmark" : "doc.on.doc")
                }.buttonStyle(POSChoice())
            }
            if preview || copyFailed {
                Text(verbatim: setup).font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 10))
                if copyFailed { Text(String(localized: "无法访问剪贴板，请手动复制。")).foregroundStyle(POS.posTextWarning) }
            }
        } else {
            Text(String(localized: "配置生成失败。可在「接入说明」查看终端命令。")).foregroundStyle(POS.posTextWarning)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            POSFormGroup {
                POSFormRow(title: String(localized: "允许本机 AI 申请读取"), icon: "checkmark.shield") {
                    Toggle(String(localized: "允许本机 AI 申请读取"), isOn: Binding(get: { access.enabled }, set: access.setEnabled))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
                ApprovalStyleRow(access: access)
                AutomaticReadRow(access: access)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        POSSegments(labels: ["MCP", String(localized: "插件"), "A2A"], selected: protocolName, width: 92) {
                            protocolName = $0
                            preview = false
                            copyFailed = false
                        }
                        Spacer()
                        Button(String(localized: "接入说明")) {
                            NSWorkspace.shared.open(folder.appendingPathComponent("README.md"))
                        }.buttonStyle(POSChoice())
                    }
                    Text([String(localized: "将配置合并到 AI 客户端的 MCP 设置，保留已有服务。"),
                          String(localized: "在「连接器」安装插件并同步后，无需重复配置。只需授权读取时，可单独运行安装命令并重新打开会话。"),
                          String(localized: "在终端运行命令以启动本机服务。客户端需使用相同的访问令牌。")][protocolName])
                        .font(.posControl).foregroundStyle(Color.hint)
                    setupControls
                }.padding(.vertical, 16)
            }
            if !access.issue.isEmpty {
                HStack {
                    Text(access.issue).foregroundStyle(POS.posTextWarning)
                    Button(String(localized: "重试")) { access.start() }.buttonStyle(POSChoice())
                }
            }
            AgentTrustSettings(access: access)
            PersonalHostRow(personalHost: access.personalHost)
            PhoneSettings(phone: access.phone)
            RemoteSettings(phone: access.phone, relay: access.phone.relay)
            if cloud.offersHostedLibrary {
                POSFormGroup {
                    POSNavigationRow(title: String(localized: "自建资料库"), icon: "icloud",
                                     value: cloud.signedIn ? cloud.username : String(localized: "未连接")) { showingCloud = true }
                }
            }
            POSFormGroup {
                POSNavigationRow(title: String(localized: "iCloud 同步"), icon: "arrow.triangle.2.circlepath.icloud",
                                 value: apple.enabled || apple.busy ? apple.status : String(localized: "未开启")) { showingApple = true }
            }
            Text(String(localized: "局域网配对无需 iCloud。仅同步你主动加入的文字。"))
                .font(.posControl).foregroundStyle(Color.hint)
        }.sheet(isPresented: $showingCloud) {
            PersonCloudView(cloud: cloud).frame(width: 640, height: 620)
        }.sheet(isPresented: $showingApple) {
            PersonAppleSyncView(sync: apple).frame(width: 640, height: 620)
        }.task(id: copied) {
            guard !copied.isEmpty else { return }
            do { try await Task.sleep(for: .seconds(2)); copied = "" } catch { return }
        }
    }
}

private struct PhoneSettings: View {
    @ObservedObject var phone: MacPhoneLink
    @State private var confirming = false
    @State private var failure = ""
    @State private var showingCode = false
    var body: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "iPhone 直连"), icon: "iphone") {
                if phone.paired {
                    Text(phone.online ? String(localized: "已配对") : String(localized: "未连接")).foregroundStyle(Color.hint)
                    if !phone.online { Button(String(localized: "重试")) { phone.resume() }.buttonStyle(POSChoice()) }
                    Button(String(localized: "解除配对")) { confirming = true }.buttonStyle(POSChoice())
                } else {
                    Button(String(localized: "配对 iPhone")) { Task { await phone.beginPairing() } }
                        .buttonStyle(POSChoice()).disabled(phone.busy)
                }
            }
            if !failure.isEmpty || !phone.issue.isEmpty {
                Text(failure.isEmpty ? phone.issue : failure).font(.posControl)
                    .foregroundStyle(POS.posTextWarning).padding(.vertical, 12)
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
                VStack(spacing: 16) {
                    Text(String(localized: "用 iPhone 扫码配对")).font(.posSection)
                    if let image = qr(code) {
                        Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 232, height: 232)
                    } else { Text(String(localized: "无法显示配对码")) }
                    Text(String(localized: "两台设备需在同一局域网。配对后自动双向同步手记文字，应用锁定时也可同步。浏览其他资料和审批申请需解锁 Mac。"))
                    Text(String(localized: "仅限本人扫码，2 分钟内有效。")).foregroundStyle(Color.hint)
                    Button(String(localized: "取消")) { phone.cancelPairing() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                }.padding(28).frame(width: 410).background(.white)
            }
        }
        .onDisappear { if phone.code != nil { phone.cancelPairing() } }
    }

    private func qr(_ code: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator",
                                    parameters: ["inputMessage": Data(code.utf8), "inputCorrectionLevel": "M"]),
              let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }
}
