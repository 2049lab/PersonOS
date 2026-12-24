import SwiftUI

struct PhoneRouteSettings: View {
    @Environment(PhoneSession.self) private var session

    var body: some View {
        if let mac = session.mac {
            Section {
                NavigationLink {
                    PrivateNetworkForm(address: mac.privateHost ?? "").id(session.device)
                } label: {
                    LabeledContent {
                        Text(verbatim: mac.privateHost ?? "未设置")
                    } label: {
                        Label("专网直连", systemImage: "network")
                    }
                }
            } footer: {
                Text("先尝试局域网，再尝试专网，最后使用已启用的中继。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct PrivateNetworkForm: View {
    @Environment(PhoneSession.self) private var session
    @State var address: String
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                TextField("Mac 的专网 IPv4 地址", text: $address)
                    .keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().disabled(busy)
                    .onChange(of: address) { message = nil }
                Button("保存并重新连接") {
                    save(address.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .disabled(busy || address.isEmpty)
                if session.mac?.privateHost != nil {
                    Button("移除专网地址", role: .destructive) { save(nil) }.disabled(busy)
                }
            } footer: {
                Text("两端先加入同一 VPN 或可互通的内网。支持 10、172.16–31、192.168 和 100.64–127 网段。只连接已配对的 Mac，请勿开放公网端口。")
            }
            if busy { ProgressView("正在连接…") }
            if let message { Text(verbatim: message).foregroundStyle(.secondary) }
        }
        .navigationTitle("专网直连")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func save(_ value: String?) {
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                try await session.setPrivateHost(value)
                address = session.mac?.privateHost ?? ""
                if session.connectionError != nil {
                    message = "设置已保存。暂时无法连接，请检查两端网络和 Mac 解锁状态。"
                } else if session.viaPrivateHost {
                    message = "已通过专网连接。"
                } else if session.viaRelay {
                    message = "当前使用中继。请检查专网地址和 VPN 连接。"
                } else {
                    message = "当前使用局域网。离开局域网后才会尝试其他连接。"
                }
            } catch { message = error.localizedDescription }
        }
    }
}
