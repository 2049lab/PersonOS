import SwiftUI
import LocalAuthentication

struct RemoteSettings: View {
    @ObservedObject var phone: MacPhoneLink
    @ObservedObject var relay: RelayHost
    @State private var showing = false
    @State private var closing = false
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            POSFormRow(title: String(localized: "跨网络连接"), icon: "network") {
                if relay.endpoint != nil {
                    Text(relay.online ? String(localized: "已连接") : String(localized: "正在连接")).foregroundStyle(Color.hint)
                    Button(String(localized: "关闭中继")) { closing = true }.buttonStyle(POSChoice()).fixedSize()
                } else {
                    Button(String(localized: "设置中继")) { showing = true }.buttonStyle(POSChoice()).fixedSize().disabled(phone.busy)
                }
            }
            if let endpoint = relay.endpoint {
                VStack(alignment: .leading, spacing: POS.posSpace8) {
                    Text(verbatim: [endpoint.server, relay.push].filter { !$0.isEmpty }.joined(separator: " · "))
                    Text(String(localized: "首次开启后，请在同一局域网打开一次 iPhone 端。Mac 锁定或睡眠期间连接暂停。"))
                }.font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true).padding(.bottom, POS.posSpace12)
            }
            if !relay.issue.isEmpty || !error.isEmpty {
                Text(error.isEmpty ? relay.issue : error).font(.posControl)
                    .foregroundStyle(POS.posTextWarning).fixedSize(horizontal: false, vertical: true).padding(.bottom, POS.posSpace12)
            }
        }
        .sheet(isPresented: $showing) { RelayEnrollment(phone: phone) }
        .alert(String(localized: "关闭跨网络连接？"), isPresented: $closing) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "关闭中继"), role: .destructive) {
                do { try phone.disableRemote(); error = "" } catch { self.error = error.localizedDescription }
            }
        } message: { Text(String(localized: "手机将停止通过中继访问这台 Mac 和接收审批通知，局域网配对会保留。")) }
    }
}

private struct RelayEnrollment: View {
    @ObservedObject var phone: MacPhoneLink
    @Environment(\.dismiss) private var dismiss
    @State private var server = ""
    @State private var code = ""
    @State private var working = false
    @State private var message = ""
    @State private var prompt: LAContext?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "跨网络连接")).font(.posSection)
            Text(String(localized: "在外也能用已配对的 iPhone 查询这台 Mac、写手记和处理申请。优先走局域网。"))
                .font(.posReading)
            TextField(String(localized: "中继地址  https://…"), text: $server)
            SecureField(String(localized: "一次性中继接入码"), text: $code)
            Text(String(localized: "仅使用你信任的中继。它能看到连接时间和通知标识，无法读取加密的资料和决定。接入码由中继管理员生成，10 分钟有效。"))
                .foregroundStyle(Color.hint).font(.posControl)
            if !message.isEmpty { Text(message).foregroundStyle(POS.posTextWarning) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(String(localized: "验证并连接")) { Task { await connect() } }
                    .buttonStyle(POSChoice(primary: true)).disabled(server.isEmpty || code.isEmpty)
            }
        }.frame(width: 414).padding(26).disabled(working).interactiveDismissDisabled(working)
            .onDisappear { prompt?.invalidate(); code = "" }
    }

    private func connect() async {
        guard !working else { return }
        working = true
        let context = LAContext()
        prompt = context
        defer { context.invalidate(); prompt = nil; working = false }
        do {
            let origin = try LinkRelay.origin(server)
            context.localizedFallbackTitle = ""
            context.touchIDAuthenticationAllowableReuseDuration = 0
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                localizedReason: String(localized: "允许配对的 iPhone 通过中继访问这台 Mac")) else { return }
            try await phone.enableRemote(server: origin, invitation: code)
            dismiss()
        } catch { message = (error as? LinkFailure)?.reason ?? String(localized: "未完成验证或连接，请重试。") }
    }
}
