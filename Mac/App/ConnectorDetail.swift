import AppKit
import SwiftUI

struct ConnectorDetail: View {
    let item: Connector
    @ObservedObject var m: PersonModel
    @ObservedObject var sync: AgentSync
    @Binding var permissions: [String: Bool]
    let allow: (String, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var changing = false
    @State private var confirmDisconnect = false
    @State private var copied = false
    @State private var plugin: URL?
    @State private var preparationError = ""

    private var enabled: Bool { item.enabled(permissions) }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            HStack(spacing: POS.posSpace12) {
                item.icon(size: POS.posSizeHeader)
                Text(item.name).font(.posPage)
                Spacer()
                POSIconButton(symbol: "xmark", label: "关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            if !scope.isEmpty {
                Text(scope).font(.posReading).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            }
            switch item {
            case .agent(let agent): connection(agent)
            case .health: HealthConnectorDetail(m: m, phone: m.localAccess.phone)
            case .appActivity: AppActivityView(store: m.appActivity, filesAllowed: enabled)
            case .applePlanner: PlannerView(store: m.planner, filesAllowed: enabled)
            case .folder: FolderConnectorView(connector: m.folders)
            case .wechat: WeChatDetail(m: m, link: m.wechat)
            case .hi: WorkerConnectionDetail(hi: m.hi)
            case .redoc: WorkerConnectionDetail(hi: m.redoc)
            case .browser: browser
            }
            if let channel = item.channel, let title = permissionTitle {
                POSFormGroup {
                    POSFormRow(title: title, icon: "checkmark.shield") {
                        Toggle(title, isOn: Binding(get: { enabled }, set: { allow(channel, $0) }))
                            .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(changing)
                    }
                }
            }
        }
        .padding(POS.posSpace24).frame(width: 520, alignment: .leading)
        .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
    }

    private var scope: String {
        switch item {
        case .folder, .health: return ""
        case .applePlanner:
            return "授权后勾选日历或清单，才会同步过去 7 天和未来 14 天的记录。提醒事项按到期或完成时间筛选。只保存标题和时间，不含备注、参与者和位置。取消勾选后停止同步，保留已有记录。"
        case .appActivity:
            return "仅在 PersonOS 运行且解锁时统计前台应用名称、标识和活跃时长。不读取窗口标题、网页或输入内容。每天一条汇总写入原件库和时间线，沿用原件库的读取授权。关闭后保留已有记录。"
        case .wechat:
            return "可导入 WeFlow 导出的微信记录，或凭应用授权自动同步。原文仅在本机明文保存，不发送给模型。"
        case .hi:
            guard m.hi.source.worker != nil else { return "" }
            return "会话同步到本机。在洞察中，勾选并确认的摘录可发给所选模型。关闭类别后停止同步，保留已存记录和偏好。来源中撤回的消息可能仍保留在本机。"
        case .redoc:
            guard m.redoc.source.worker != nil else { return "" }
            return "按空间或文档所有者同步你能读取的普通文档。正文同步到本机，不含表格、评论和附件。在洞察中，勾选并确认的摘录可发给所选模型。"
        case .agent(let agent):
            let plugin = agent.hasPlugin ? "同一个 PersonOS 插件还可申请读取资料，经 Mac 或 iPhone 批准后取回摘录。" : ""
            let preview = enabled && !sync.connected.contains(agent) && m.previewAgents.contains(agent)
                ? "只读预览从原文件读取对话。" : ""
            return "\(preview)开启同步后，历史和新增对话会保存到本机 Kristal 库，可按正文搜索。\(plugin)"
        case .browser:
            return "在 Chrome 或 Dia 点工具栏的 PersonOS，预览当前网页或对话后保存到本机。自动保存需在扩展中按站点开启。"
        }
    }

    private var permissionTitle: String? {
        switch item {
        case .agent: "允许访问本机 AI 会话（所有 Agent）"
        case .browser: "允许浏览器扩展访问剪藏"
        default: nil
        }
    }

    @ViewBuilder private func connection(_ agent: LocalAgent) -> some View {
        let linked = sync.connected.contains(agent)
        let busy = changing || sync.configuring.contains(agent)
        POSFormGroup {
            POSFormRow(title: linked ? "已开启正文同步" : "未开启正文同步", icon: "link") {
                if linked {
                    Button("断开连接") { confirmDisconnect = true }
                        .buttonStyle(POSChoice()).disabled(busy)
                        .alert("断开与 \(agent.name) 的连接？", isPresented: $confirmDisconnect) {
                            Button("取消", role: .cancel) {}
                            Button("断开连接", role: .destructive) { update(agent, connect: false) }
                        } message: {
                            Text(agent.hasPlugin ? "停止同步并尝试卸载插件。已经保存的对话会保留。" : "停止同步。已经保存的对话会保留。")
                        }
                } else if sync.available(agent) {
                    Button(agent.hasPlugin ? "安装插件并同步" : "开启同步") { update(agent, connect: true) }
                        .buttonStyle(POSChoice(primary: true)).disabled(!enabled || busy || sync.scanning)
                } else {
                    Button("重新查找") { Task { await sync.discover() } }
                        .buttonStyle(POSChoice()).disabled(!enabled || sync.scanning || busy)
                }
            }
            if linked {
                let state = sync.progress[agent] ?? AgentProgress()
                let active = state.scanning || state.pending > 0
                let paused = !enabled || sync.paused
                let notice = paused ? "同步已暂停" : state.issue
                ConnectorSyncRows(
                    frequency: SyncCadence.standard.agentLabel(plugin: sync.plugins[agent]?.hasHook == true, minutes: sync.minutes),
                    lastSuccess: sync.lastSuccess(agent), notice: notice, running: active && !paused,
                    queued: sync.again.contains(agent), disabled: paused || busy
                ) { sync.enqueue(agent) }
                AgentIntervalRow(sync: sync)
            } else {
                POSFormRow(title: enabled ? sync.detail(agent) : "本机 AI 会话访问已暂停", icon: "clock") {}
            }
            if let pluginState = sync.plugins[agent] {
                POSFormRow(title: pluginState.label, icon: "puzzlepiece.extension") {
                    if linked, let action = pluginState.installLabel {
                        Button(action) { sync.configure(agent, action: pluginState.checkOnly ? .status : .install) }
                            .buttonStyle(POSChoice()).disabled(!enabled || busy)
                    } else if pluginState == .removalFailed && !linked {
                        Button("重试卸载") { sync.configure(agent, action: .remove) }
                            .buttonStyle(POSChoice()).disabled(busy)
                    }
                }
                if pluginState == .conflict || pluginState == .foreign {
                    Text("请先在 \(agent.name) 核对已有的 PersonOS 插件或 MCP，保留一个入口。目录同步不受影响。")
                        .font(.posMeta).foregroundStyle(Color.hint).padding(.bottom, POS.posSpace12)
                } else if pluginState == .current {
                    Text("在 \(agent.name) 中确认插件并重新打开会话后生效。")
                        .font(.posMeta).foregroundStyle(Color.hint).padding(.bottom, POS.posSpace12)
                }
            }
        }
        if !sync.issue.isEmpty {
            Text(sync.issue).font(.posControl).foregroundStyle(POS.posTextDanger)
        }
    }

    private func update(_ agent: LocalAgent, connect: Bool) {
        changing = true
        Task {
            defer { changing = false }
            if connect { await sync.connect([agent]) }
            else { await sync.disconnect(agent) }
        }
    }

    private func prepareBrowser() {
        changing = true
        preparationError = ""
        let support = ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
            ? Library.support.deletingLastPathComponent() : Library.support.appendingPathComponent("Application Support")
        let installer = BrowserExtension(app: Bundle.main.bundleURL, applicationSupport: support)
        Task {
            defer { changing = false }
            do {
                plugin = try await Task.detached(priority: .userInitiated) { try installer.prepare() }.value
            } catch {
                preparationError = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var browser: some View {
        POSFormGroup {
            POSFormRow(title: "Chrome 和 Dia 本机连接器", icon: "link") {
                if plugin != nil {
                    Label("已准备", systemImage: "checkmark.circle").foregroundStyle(POS.posTextSuccess)
                } else {
                    Button(changing ? "正在准备…" : "准备扩展", action: prepareBrowser)
                        .buttonStyle(POSChoice(primary: true)).disabled(changing)
                }
            }
            if let plugin {
                POSFormRow(title: "扩展目录", icon: "puzzlepiece.extension") {
                    Button(copied ? "已复制" : "复制路径") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(plugin.path, forType: .string)
                    }.buttonStyle(POSChoice())
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([plugin]) }
                        .buttonStyle(POSChoice())
                }
            }
        }
        let hint = plugin == nil
            ? "准备扩展会为这两个浏览器注册 PersonOS 本机连接器。扩展需在浏览器中手动加载。"
            : "复制路径后，在浏览器的扩展管理页开启开发者模式，选择「加载已解压的扩展程序」。按 ⇧⌘G 粘贴路径，选择该目录。更新后点「重新加载」。"
        Text(preparationError.isEmpty ? hint : preparationError)
            .font(.posControl).foregroundStyle(preparationError.isEmpty ? Color.hint : POS.posTextDanger)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
    }
}
