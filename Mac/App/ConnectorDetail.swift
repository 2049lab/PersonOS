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
    @State private var browserState = [String: Any]()
    @State private var pluginPath = ""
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
            case .cloud(let app): CloudDetail(app: app, cloud: m.cloud)
            case .agent(let agent): connection(agent)
            case .health: HealthConnectorDetail(m: m, phone: m.localAccess.phone)
            case .calendar: AppleCalendarDetail(model: m, enabled: enabled)
            case .folder: FolderConnectorView(connector: m.folders)
            case .wechat: WeChatDetail(m: m, link: m.wechat)
            case .hi: HiConnectionDetail(hi: m.hi)
            case .redoc: HiConnectionDetail(hi: m.redoc)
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
        case .cloud, .folder, .health, .calendar: return ""
        case .wechat:
            return "可导入 WeFlow 导出的微信记录，或凭应用授权自动同步。消息以明文保存在本机，可用本机模型搜索。只有你在 Mac 上勾选并批准的摘录才会交给 Agent。"
        case .hi:
            return "会话同步到本机。在洞察中，勾选并确认的摘录可发给所选模型。关闭类别后停止同步，保留已存记录和偏好。Hi 撤回的消息可能仍保留在本机。"
        case .redoc:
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

    private func browserAction(_ action: String, _ target: ClipBrowser) {
        changing = true
        copied = false
        preparationError = ""
        Task {
            defer { changing = false }
            do {
                let result = try await WelcomeBrowser().handle(["act": action, "id": target.rawValue])
                if let path = result["path"] as? String { pluginPath = path }
                browserState = result
            } catch {
                preparationError = error.localizedDescription
            }
        }
    }

    private func browserRow(_ target: ClipBrowser) -> some View {
        let status = browserState[target.rawValue] as? [String: Any] ?? [:]
        let installed = status["installed"] as? Bool == true
        let prepared = status["prepared"] as? Bool == true
        let connected = status["connected"] as? Bool == true && enabled
        let label: String = {
            if status.isEmpty { return "正在检查…" }
            if !installed { return "未找到浏览器" }
            if status["conflict"] as? Bool == true { return "已有其他连接器" }
            if !enabled || status["paused"] as? Bool == true { return "已暂停" }
            if connected { return "已连接 · " + (status["version"] as? String ?? "") }
            if status["needsReload"] as? Bool == true { return "请重新加载" }
            return prepared ? "已准备，待验证" : "未准备"
        }()
        return POSFormRow(title: target.title, icon: "globe") {
            Text(label).foregroundStyle(connected ? POS.posTextSuccess : Color.hint)
            if installed {
                Button(prepared ? "管理扩展" : "准备扩展") {
                    browserAction(prepared ? "open" : "prepare", target)
                }.buttonStyle(POSChoice()).disabled(changing)
            }
        }
    }

    @ViewBuilder private var browser: some View {
        let ready = ClipBrowser.allCases.first {
            (browserState[$0.rawValue] as? [String: Any])?["prepared"] as? Bool == true
        }
        POSFormGroup {
            browserRow(.chrome)
            browserRow(.dia)
            if let ready, !pluginPath.isEmpty {
                POSFormRow(title: "扩展目录", icon: "puzzlepiece.extension") {
                    Button(copied ? "已复制" : "复制路径") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(pluginPath, forType: .string)
                    }.buttonStyle(POSChoice())
                    Button("在访达中显示") { browserAction("reveal", ready) }.buttonStyle(POSChoice())
                }
            }
        }
        .task {
            let manager = WelcomeBrowser()
            while !Task.isCancelled {
                if !changing, let result = try? await manager.handle(["act": "status"]),
                   !Task.isCancelled, !changing {
                    browserState = result
                    pluginPath = result["path"] as? String ?? ""
                }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
        let hint = ready == nil
            ? "先为所选浏览器准备本机连接器，再在浏览器中加载扩展。"
            : "在扩展管理页开启开发者模式，选择「加载已解压的扩展程序」，按 ⇧⌘G 粘贴目录路径。已加载过的扩展只需重新加载。点工具栏中的 PersonOS 验证连接。若管理页未打开，请从浏览器菜单进入扩展管理页。"
        Text(preparationError.isEmpty ? hint : preparationError)
            .font(.posControl).foregroundStyle(preparationError.isEmpty ? Color.hint : POS.posTextDanger)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
    }
}
