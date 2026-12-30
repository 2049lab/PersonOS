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
                        note("无法确认登录项归属。请检查原安装，PersonOS 不会替换或停止它。")
                    } else if state.mode == "unpaired" {
                        if state.canPair { setup }
                        else { note("检测到原有设置。为保护配对和待发内容，未创建新连接。") }
                    } else { controls(state) }
                }
                if !message.isEmpty { Text(message).foregroundStyle(POS.posTextWarning) }
                HStack {
                    Button("刷新状态") { Task { await refresh() } }.buttonStyle(POSChoice()).disabled(busy || pairing != nil)
                    if busy { ProgressView().controlSize(.small) }
                }
            }.font(.posControl).padding(.top, 8)
        } label: {
            HStack {
                Text("后台同步").font(.posSection)
                Spacer()
                Text(summary).font(.posMeta).foregroundStyle(Color.hint)
            }
        }
        .task { await refresh() }
        .onDisappear { cancelPairing() }
        .alert(item: $action) { item in
            let pause = item == .stop
            let adopt = item == .adopt
            let title = pause ? "暂停后台同步？" : adopt ? "由 PersonOS 接管原登录项？" : "开启后台同步？"
            let detail = pause ? "只移除当前应用的登录项，保留原配对、设置和待发队列。" :
                (adopt ? "先验证配对，再替换原登录项。原程序不会被删除，沿用原排程和待发队列。" : "沿用当前配对和同步范围，登录时自动启动。") +
                "退出应用后仍可同步，接收端会随应用升级重启。"
            return Alert(title: Text(title), message: Text(detail),
                         primaryButton: .default(Text(pause ? "暂停" : adopt ? "接管并开启" : "开启")) { apply(item) },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    private var summary: String {
        guard let state else { return message.isEmpty ? "检查中" : "无法检查" }
        switch state.ownership {
        case "conflict": return "需要检查"
        case "external": return "其他安装管理"
        case "bundled": return state.needsRestart ? "等待升级" : state.loaded ? "已启用" : "尚未启动"
        default: return state.mode == "unpaired" ? "未设置" : "已暂停"
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func controls(_ state: BundledNodeStatus) -> some View {
        let external = state.ownership == "external"
        let overlap = !Set(state.sources).isDisjoint(with: desktopSources.map(\.id))
        let receiver = state.mode == "inbox"
        if receiver { note("接收端 · 使用原来的主机配对和网络设置。") }
        else if let minutes = state.intervalMinutes {
            let names = state.sources.compactMap { LocalAgent(rawValue: $0)?.name }.joined(separator: "、")
            note("发送端 · 每 \(minutes) 分钟检查一次。\(names.isEmpty ? "" : "会话来源为 " + names + "。")")
        } else { note("无法读取原有同步设置，请先检查配置。") }
        if let sync = state.sync {
            Text("上次扫描 · \(sync.pending) 待发送 · \(sync.delivered) 已确认 · \(sync.failures) 失败").font(.posMeta)
        }
        if external { note("检测到其他安装的登录项。确认接管前不会更改它。") }
        if overlap { note("桌面端已选择相同会话来源，请先取消重复选择并保存。") }
        if receiver && personalHost.config.hosting { note("这台 Mac 已在桌面托管。请先停止其中一项服务。") }
        HStack {
            if external || !state.loaded || state.needsRestart {
                Button(external ? "接管…" : state.needsRestart ? "更新接收端…" : "开启…") {
                    action = external ? .adopt : .start
                }.buttonStyle(POSChoice()).disabled(overlap || (receiver ? personalHost.config.hosting : state.intervalMinutes == nil))
            }
            if state.ownership == "bundled" {
                Button("暂停…") { action = .stop }.buttonStyle(POSChoice())
            }
        }.disabled(busy)
    }

    @ViewBuilder private var setup: some View {
        if pairing != nil {
            if code.isEmpty { ProgressView().controlSize(.small) }
            else {
                note("两分钟内在自己的主机粘贴请求。只勾选「同步 AI 会话」，取消浏览权限。")
                Button(copied ? "已复制" : "复制配对请求") { copied = AgentClipboard.copy(code) }.buttonStyle(POSChoice())
            }
            Button("取消") { cancelPairing() }.buttonStyle(POSChoice())
        } else {
            note("退出应用后，仍可定时发送所选来源的新会话。请单独配对，只授予「同步 AI 会话」。")
            TextField("主机私网地址或 .local 名称", text: $address).textFieldStyle(.roundedBorder)
            Menu("选择会话来源（\(sources.count)）") {
                ForEach(LocalAgent.allCases) { agent in
                    Toggle(agent.name, isOn: Binding(get: { sources.contains(agent) }, set: { include in
                        if include { sources.insert(agent) } else { sources.remove(agent) }
                    })).disabled(desktopSources.contains(agent))
                }
            }.fixedSize()
            if !sources.isEmpty { note(sources.map(\.name).sorted().joined(separator: "、")) }
            Button("生成后台配对请求") { beginPairing() }.buttonStyle(POSChoice())
                .disabled(busy || !PersonalHostWire.accepts(host) || sources.isEmpty || !sources.isDisjoint(with: desktopSources))
        }
    }

    private var host: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func refresh() async {
        busy = true
        message = ""
        defer { busy = false }
        do { state = try await BundledNode.status() }
        catch { state = nil; message = (error as? LinkFailure)?.reason ?? "无法读取同步状态。" }
    }

    private func apply(_ action: BundledNode.Action) {
        guard let state, !busy else { return }
        busy = true
        Task {
            do {
                if action != .stop { try await personalHost.authenticate("允许后台同步使用本机原有配对") }
                try await BundledNode.perform(action, confirmed: state)
                await refresh()
            } catch {
                await refresh()
                message = (error as? LinkFailure)?.reason ?? "请刷新并检查后台权限。"
            }
        }
    }

    private func beginPairing() {
        let selection = BundledNodePair(host: host, sources: sources.map(\.id).sorted())
        pairing = Task {
            defer { pairing = nil; clearRequest() }
            do {
                try await personalHost.authenticate("允许后台同步与这台主机配对")
                try Task.checkCancellation()
                try await BundledNode.pair(selection) { value in code = value }
                await refresh()
            } catch {
                guard !Task.isCancelled else { return }
                await refresh()
                message = (error as? LinkFailure)?.reason ?? "配对未完成，请重试。"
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
