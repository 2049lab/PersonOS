import SwiftUI

/// Separate from the desktop's broader browsing grant. An upload-only Node has its own identity.
struct BundledNodeSettings: View {
    @ObservedObject var personalHost: PersonalHostGateway
    let desktopSources: Set<LocalAgent>
    @State private var state: BundledNodeStatus?
    @State private var action: BundledNode.Action?
    @State private var expanded = false
    @State private var busy = false
    @State private var message = ""
    @State private var address = ""
    @State private var sources = Set<LocalAgent>()
    @State private var code = ""
    @State private var copied = false
    @State private var pairing: Task<Void, Never>?

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                if let state {
                    if state.ownership == "conflict" {
                        note(String(localized: "无法确认登录项归属。请检查原安装，PersonOS 不会替换或停止它。"))
                    } else if state.mode == "unpaired" {
                        if state.canPair { setup }
                        else { note(String(localized: "检测到原有设置。为保护配对和待发内容，未创建新连接。")) }
                    } else { controls(state) }
                    if (state.canPair || state.mode == "inbox") && ["none", "bundled"].contains(state.ownership),
                       !personalHost.config.hosting, pairing == nil {
                        BundledInboxSettings(first: state.canPair) { request in
                            configureInbox(request, confirmed: state)
                        }.disabled(busy)
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(POS.posTextWarning) }
                HStack {
                    Button(String(localized: "刷新状态")) { Task { await refresh() } }.buttonStyle(POSChoice()).disabled(busy || pairing != nil)
                    if busy { ProgressView().controlSize(.small) }
                }
            }.font(.posControl).padding(.top, 8)
        } label: {
            HStack {
                Text(String(localized: "后台同步")).font(.posSection)
                Spacer()
                Text(summary).font(.posMeta).foregroundStyle(Color.hint)
            }
        }
        .task { await refresh() }
        .onDisappear { cancelPairing() }
        .alert(item: $action) { item in
            let pause = item == .stop
            let adopt = item == .adopt
            let title = pause ? String(localized: "暂停后台同步？") : adopt ? String(localized: "由 PersonOS 接管原登录项？") : String(localized: "开启后台同步？")
            let detail = pause ? String(localized: "只移除当前应用的登录项，保留原配对、设置和待发队列。") :
                adopt ? String(localized: "先验证配对，再替换原登录项。原程序不会被删除，沿用原排程和待发队列。退出应用后仍可同步，接收端会随应用升级重启。") :
                String(localized: "沿用当前配对和同步范围，登录时自动启动。退出应用后仍可同步，接收端会随应用升级重启。")
            return Alert(title: Text(title), message: Text(detail),
                         primaryButton: .default(Text(pause ? String(localized: "暂停") : adopt ? String(localized: "接管并开启") : String(localized: "开启"))) { apply(item) },
                         secondaryButton: .cancel(Text(String(localized: "取消"))))
        }
    }

    private var summary: String {
        guard let state else { return message.isEmpty ? String(localized: "检查中") : String(localized: "无法检查") }
        switch state.ownership {
        case "conflict": return String(localized: "需要检查")
        case "external": return String(localized: "其他安装管理")
        case "bundled": return state.needsRestart ? String(localized: "等待升级") : state.loaded ? String(localized: "已启用") : String(localized: "尚未启动")
        default: return state.mode == "unpaired" ? String(localized: "未设置") : String(localized: "已暂停")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func controls(_ state: BundledNodeStatus) -> some View {
        let external = state.ownership == "external"
        let overlap = !Set(state.sources).isDisjoint(with: desktopSources.map(\.id))
        let receiver = state.mode == "inbox"
        if receiver { note(String(localized: "接收端 · 使用原来的主机配对和网络设置。")) }
        else if let minutes = state.intervalMinutes {
            let names = state.sources.compactMap { LocalAgent(rawValue: $0)?.name }.formatted(.list(type: .and, width: .short))
            let interval = minutes.formatted()
            note(names.isEmpty ? String(localized: "发送端 · 每 \(interval) 分钟检查一次。") :
                String(localized: "发送端 · 每 \(interval) 分钟检查一次。会话来源为 \(names)。"))
        } else { note(String(localized: "无法读取原有同步设置，请先检查配置。")) }
        if let sync = state.sync {
            Text(String(localized: "上次扫描 · \(sync.pending.formatted()) 待发送 · \(sync.delivered.formatted()) 已确认 · \(sync.failures.formatted()) 失败")).font(.posMeta)
        }
        if external { note(String(localized: "检测到其他安装的登录项。确认接管前不会更改它。")) }
        if overlap { note(String(localized: "桌面端已选择相同会话来源，请先取消重复选择并保存。")) }
        if receiver && personalHost.config.hosting { note(String(localized: "这台 Mac 已在桌面托管。请先停止其中一项服务。")) }
        HStack {
            if external || !state.loaded || state.needsRestart {
                Button(external ? String(localized: "接管…") : state.needsRestart ? String(localized: "更新接收端…") : String(localized: "开启…")) {
                    action = external ? .adopt : .start
                }.buttonStyle(POSChoice()).disabled(overlap || (receiver ? personalHost.config.hosting : state.intervalMinutes == nil))
            }
            if state.ownership == "bundled" {
                Button(String(localized: "暂停…")) { action = .stop }.buttonStyle(POSChoice())
            }
        }.disabled(busy)
    }

    @ViewBuilder private var setup: some View {
        if pairing != nil {
            if code.isEmpty { ProgressView().controlSize(.small) }
            else {
                note(String(localized: "两分钟内在自己的主机粘贴请求。只勾选「同步 AI 会话」，取消浏览权限。"))
                Button(copied ? String(localized: "已复制") : String(localized: "复制配对请求")) { copied = AgentClipboard.copy(code) }.buttonStyle(POSChoice())
            }
            Button(String(localized: "取消")) { cancelPairing() }.buttonStyle(POSChoice())
        } else {
            note(String(localized: "退出应用后，仍可定时发送所选来源的新会话。请单独配对，只授予「同步 AI 会话」。"))
            TextField(String(localized: "主机私网地址或 .local 名称"), text: $address).textFieldStyle(.roundedBorder)
            Menu(String(localized: "选择会话来源（\(sources.count.formatted())）")) {
                ForEach(LocalAgent.allCases) { agent in
                    Toggle(agent.name, isOn: Binding(get: { sources.contains(agent) }, set: { include in
                        if include { sources.insert(agent) } else { sources.remove(agent) }
                    })).disabled(desktopSources.contains(agent))
                }
            }.fixedSize()
            if !sources.isEmpty { note(sources.map(\.name).sorted().formatted(.list(type: .and, width: .short))) }
            Button(String(localized: "生成后台配对请求")) { beginPairing() }.buttonStyle(POSChoice())
                .disabled(busy || !PersonalHostWire.accepts(host) || sources.isEmpty || !sources.isDisjoint(with: desktopSources))
        }
    }

    private var host: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() async {
        busy = true
        message = ""
        defer { busy = false }
        do { state = try await BundledNode.status() }
        catch { state = nil; message = (error as? LinkFailure)?.reason ?? String(localized: "无法读取同步状态。") }
    }

    private func apply(_ action: BundledNode.Action) {
        guard let state, !busy else { return }
        busy = true
        Task {
            do {
                if action != .stop { try await personalHost.authenticate(String(localized: "允许后台同步使用本机原有配对")) }
                try await BundledNode.perform(action, confirmed: state)
                await refresh()
            } catch {
                await refresh()
                message = (error as? LinkFailure)?.reason ?? String(localized: "请刷新并检查后台权限。")
            }
        }
    }

    private func configureInbox(_ request: BundledInboxRequest, confirmed: BundledNodeStatus) {
        guard !busy else { return }
        busy = true
        Task {
            do {
                try await personalHost.authenticate(String(localized: "允许接收端使用指定私网地址"))
                try await BundledNode.configureInbox(request, confirmed: confirmed)
                await refresh()
            } catch {
                await refresh()
                message = (error as? LinkFailure)?.reason ?? String(localized: "无法更改接收端，请检查网络和配对。")
            }
        }
    }

    private func beginPairing() {
        let selection = BundledNodePair(host: host, sources: sources.map(\.id).sorted())
        pairing = Task {
            defer { pairing = nil; clearRequest() }
            do {
                try await personalHost.authenticate(String(localized: "允许后台同步与这台主机配对"))
                try Task.checkCancellation()
                try await BundledNode.pair(selection) { value in code = value }
                await refresh()
            } catch {
                guard !Task.isCancelled else { return }
                await refresh()
                message = (error as? LinkFailure)?.reason ?? String(localized: "配对未完成，请重试。")
            }
        }
    }

    private func clearRequest() {
        if copied { AgentClipboard.clear() }
        code = ""
        copied = false
    }

    private func cancelPairing() {
        pairing?.cancel()
        clearRequest()
    }
}

private struct BundledInboxSettings: View {
    let first: Bool
    let submit: (BundledInboxRequest) -> Void
    @State private var interfaces = [PersonalHostNetwork.LocalAddress]()
    @State private var address = ""
    @State private var code = ""
    @State private var confirming = false

    private var request: ComputerRequest? { try? ComputerRequest.parse(code) }

    var body: some View {
        DisclosureGroup(first ? String(localized: "将这台 Mac 设为后台接收端") : String(localized: "接收地址与设备")) {
            VStack(alignment: .leading, spacing: 10) {
                Text(String(localized: "只使用所选私网 IPv4。请在局域网、ZeroTier 或 Tailscale 已连接时选择。"))
                    .foregroundStyle(Color.hint)
                HStack {
                    Menu(address.isEmpty ? String(localized: "选择本机地址") : address) {
                        ForEach(interfaces) { item in
                            Button(item.title) { address = item.address }
                        }
                    }.frame(width: 214)
                    Button(String(localized: "刷新地址")) { reload() }.buttonStyle(POSChoice())
                }
                if interfaces.isEmpty { Text(String(localized: "未找到可用的私网地址。")).foregroundStyle(Color.hint) }
                SecureField(first ? String(localized: "粘贴发送端的配对请求") : String(localized: "添加设备时粘贴配对请求"), text: $code)
                    .textFieldStyle(.roundedBorder)
                if let request { Text(String(localized: "待批准设备 · \(request.name)")) }
                Button(code.isEmpty && !first ? String(localized: "更改接收地址…") : String(localized: "批准设备…")) { confirming = true }
                    .buttonStyle(POSChoice())
                    .disabled(address.isEmpty || ((first || !code.isEmpty) && request == nil))
            }.padding(.top, 8)
        }
        .onAppear { reload() }
        .onDisappear { code = "" }
        .alert(code.isEmpty ? String(localized: "更改接收地址？") : String(localized: "批准这台设备上传会话？"), isPresented: $confirming) {
            Button(String(localized: "确认")) {
                guard !first && code.isEmpty || request != nil else { return }
                submit(.init(address: address, code: code.isEmpty ? nil : code))
                code = ""
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(code.isEmpty ? String(localized: "已有设备将只通过 \(address) 接入。需在发送端同步修改主机地址。") :
                    String(localized: "仅授予上传会话权限，接收地址为 \(address)。首次配对后请再开启后台同步。"))
        }
    }

    private func reload() {
        interfaces = PersonalHostNetwork.localAddresses()
        if !interfaces.contains(where: { $0.address == address }) { address = "" }
    }
}
