import AppKit
import ServiceManagement
import SwiftUI

private let controls: [(String, String)] = [
    ("通用", "gearshape"), ("快捷键", "command"), ("数据与存储", "internaldrive"), ("隐私", "lock"), ("模型与回复", "slider.horizontal.3"), ("关于", "info.circle"),
]

struct ControlCenterView: View {
    static let assistantIndex = 4
    @EnvironmentObject private var pa: PASettings
    @ObservedObject var m: PersonModel
    @State private var detailPosition = ScrollPosition(edge: .top)
    @State private var permissions = [String: Bool]()
    @State private var rows = [DBRow]()
    @State private var accessTab = 0
    @State private var login = SMAppService.mainApp.status == .enabled
    @AppStorage("poShortcut") private var hot = 0
    private let channels = [
        "browser": "浏览器插件", "media": "本地照片与视频", "files": "文件与录音", "manual": "手记", "agents": "本地 AI 会话",
        "chat": "本机聊天", "access": "跨应用访问",
    ]
    private func refresh() async {
        do {
            (permissions, rows) = try await m.local.status()
        } catch {
            m.error = error.localizedDescription
        }
    }
    private func enabled(_ name: String) -> Bool { permissions[name] != false }
    private func allow(_ key: String, _ value: Bool) {
        Task {
            do {
                try await m.local.access(key, enable: value)
                if key == "chat" && !value { pa.setExcerpts(false) }
                if key == "agents" { m.refreshSessions(); await m.agents.resume() }
                m.reload()
            } catch { m.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if m.page == .access {
                access
            } else if m.page == .sources {
                ConnectorGallery(m: m, sync: m.agents, cloud: m.cloud, hi: m.hi, wechat: m.wechat, redoc: m.redoc, permissions: $permissions, allow: allow)
            } else {
                POSSplitView {
                    side
                } detail: {
                    ScrollView {
                        VStack(alignment: .leading, spacing: POS.posSpace20) {
                            preferences
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .scrollPosition($detailPosition)
                    .onChange(of: m.settingsKey) { _, _ in
                        detailPosition.scrollTo(edge: .top)
                    }
                }
            }
        }.task(id: m.revision) { await refresh() }
    }

    private var side: some View {
        POSDirectoryRows {
            ForEach(controls.indices, id: \.self) { i in
                Button {
                    m.settingsKey = i
                } label: {
                    HStack(spacing: POS.posSpace12) {
                        Image(systemName: controls[i].1).font(.posTitle).frame(width: POS.posSizeButton)
                        Text(controls[i].0)
                        Spacer()
                    }
                    .font(.posControl).foregroundStyle(m.settingsKey == i ? Color.ink : Color.hint)
                    .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeHeader)
                    .posSelection(m.settingsKey == i, sliding: true)
                }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(m.settingsKey == i ? .isSelected : [])
            }
        }
    }

    private var access: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            POSPageHeader(SectionID.access.rawValue) {
                POSSegments(labels: ["AI 与设备", "授权审计", "访问权限", "访问记录"], selected: accessTab, width: 84) {
                    accessTab = $0
                }
            } actions: {
                Button("管理连接器") { m.route(.sources) }.buttonStyle(POSChoice())
            }
            ScrollView {
                if accessTab == 0 {
                    AccessSettings(access: m.localAccess, cloud: m.hosted, apple: m.appleSync)
                } else if accessTab == 1 {
                    AccessHistoryView(access: m.localAccess, cloud: m.hosted)
                } else if accessTab == 3 {
                    if rows.isEmpty { Text("还没有访问记录").padding(.top, 60).foregroundStyle(Color.muted) }
                    LazyVStack(spacing: 0) {
                        ForEach(rows.indices, id: \.self) { idx in
                            let r = rows[idx]
                            if idx > 0 { Rule() }
                            POSFormRow(
                                title: channels[r["channel"]] ?? LocalAgent.allCases.first(where: { $0.key == r["channel"] })?.name ?? r["channel"],
                                icon: "clock"
                            ) {
                                Text(Date(timeIntervalSince1970: Double(r["stamp"]) ?? 0).formatted(
                                    date: .abbreviated, time: .standard)).font(.posTime).foregroundStyle(Color.muted)
                                Text(r["action"])
                                if !r["item"].isEmpty && r["action"] != "移除" {
                                    Button("查看原件") { m.open(r["item"]) }.buttonStyle(POSChoice())
                                }
                            }
                        }
                    }
                } else {
                    let icons = ["browser": "globe", "chat": "bubble.left", "media": "photo.on.rectangle",
                                 "files": "folder", "agents": "bubble.left.and.bubble.right"]
                    POSFormGroup {
                        ForEach(["browser", "chat", "media", "files", "agents"], id: \.self) { key in
                            let title = key == "chat" ? "外部资料分析" : channels[key] ?? key
                            POSFormRow(title: title, icon: icons[key] ?? "lock") {
                                Toggle(title, isOn: Binding(get: { enabled(key) }, set: { allow(key, $0) }))
                                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            }.help([
                                    "browser": "允许保存和回读浏览器剪藏", "chat": "管理云端应用读取和文件夹分析。PersonOS 内的提问和引用照常可用。",
                                    "media": "允许读取已导入的照片与视频", "agents": "允许本机会话索引、会话导入和已连接 Agent 的同步。暂停后保留已有记录。",
                                    "files": "允许手动复制所选文件",
                                ][key] ?? "")
                        }
                    }
                }
            }.padding(POS.posSpace24).posCanvas()
                .onReceive(m.localAccess.$revision) { _ in
                    if accessTab == 3 { Task { await refresh() } }
                }.task(id: accessTab) {
                    if accessTab == 3 { await refresh() }
                }
        }
    }

    @ViewBuilder private var preferences: some View {
        if m.settingsKey != Self.assistantIndex {
            HStack(spacing: POS.posSpace12) {
                POIcon(icon: controls[m.settingsKey].1, fill: POS.posSurfaceSubtle, size: POS.posSizeHeader)
                Text(controls[m.settingsKey].0).font(.posSection)
            }
        }
        switch m.settingsKey {
        case 0:
            POSFormGroup {
                POSFormRow(title: "登录时启动", icon: "power") {
                    Toggle("登录时启动", isOn: Binding(get: { login }, set: setLogin))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            POSFormGroup {
                POSNavigationRow(title: "快捷浮窗", icon: "command", value: HotKeys.names[hot]) { m.settingsKey = 1 }
                POSNavigationRow(title: "桌面小组件", icon: "rectangle.grid.2x2", value: "隐私选项") { m.settingsKey = 3 }
                POSNavigationRow(title: "使用与授权", icon: "checkmark.shield") { m.route(.access) }
                POSNavigationRow(title: SectionID.sources.rawValue, icon: SectionID.sources.icon) { m.route(.sources) }
            }
        case 1:
            POSFormGroup {
                POSFormRow(title: "全局记录与提问", icon: "command") {
                    POSValueMenu(label: "全局记录与提问", choices: HotKeys.names, current: HotKeys.names[hot]) {
                        m.setHotKey?($0)
                    }
                }
            }
            POSFormGroup {
                shortcut("立即锁定", "lock", "⌘ L")
                shortcut("新建手记", "square.and.pencil", "⌘ N")
                shortcut("查找原件", "magnifyingglass", "⌘ F")
                shortcut("打开或收起提问", "command", "⌘ K")
                shortcut("保存记录", "checkmark", "⌘ Return")
                shortcut("时间线缩放", "plus.magnifyingglass", "⌘ + / −")
            }
        case 2:
            POSFormGroup {
                POSFormRow(title: "本机原件库", icon: "internaldrive") {
                    Button("在访达中显示") { m.openOriginals() }.buttonStyle(POSChoice())
                }.help("Kristal 保管手记、剪藏、导入会话与文件。请在应用内管理原件。")
                POSFormRow(title: "应用数据", icon: "folder") {
                    Button("在访达中显示") { NSWorkspace.shared.open(Library.support) }.buttonStyle(POSChoice())
                }.help("草稿、手动整理的记忆、聊天记录、本机偏好和操作日志。")
                POSFormRow(title: "已导入的照片与视频", icon: "photo.on.rectangle") {
                    Button("重新读取") {
                        m.reload()
                        m.notify("已请求刷新")
                    }.buttonStyle(POSChoice()).disabled(permissions["media"] != true)
                    Button("在访达中显示") { m.openMedia() }.buttonStyle(POSChoice())
                }.help("只读取已导入这台 Mac 的本地副本。")
            }
            sessionIndex
            POSFormGroup {
                POSNavigationRow(title: "使用与授权", icon: "checkmark.shield") { m.route(.access) }
            }
        case 3:
            POSFormGroup {
                POSFormRow(title: "应用锁", icon: "lock") {
                    Button("立即锁定") { m.lockNow?() }.buttonStyle(POSChoice())
                }
                POSFormRow(title: "触控 ID", icon: "touchid") {
                    Text("每次解锁时验证").foregroundStyle(Color.hint)
                }
                POSFormRow(title: "文件保险箱 (FileVault)", icon: "internaldrive") {
                    Label("本次解锁时已开启", systemImage: "checkmark.circle")
                        .foregroundStyle(POS.posTextSuccess)
                }
            }
            POSFormGroup {
                if let lock = m.appLock {
                    MacIdleLockRow(timeout: lock.timeout)
                }
                POSFormRow(title: "锁屏或休眠时锁定", icon: "moon") {
                    Text("始终").foregroundStyle(Color.hint)
                }
            }
            POSFormGroup {
                POSFormRow(title: "桌面小组件", icon: "rectangle.grid.2x2") {
                    Text("仅显示数量和时段").foregroundStyle(Color.hint)
                }
                POSNavigationRow(title: "使用与授权", icon: "checkmark.shield") { m.route(.access) }
            }
        case Self.assistantIndex:
            PAConfigurationView(desk: m.desk)
        default:
            POSFormGroup {
                POSFormRow(title: "PersonOS", icon: "app") {
                    Text("本地版  ·  " + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1"))
                        .foregroundStyle(Color.muted)
                }
            }
        }
    }

    private var sessionIndex: some View {
        let allowed = permissions["agents"] == true
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            POSFormGroup {
                POSFormRow(title: "本机会话索引", icon: "bubble.left.and.bubble.right") {
                    if permissions["agents"] == false {
                        Text("访问已暂停").foregroundStyle(Color.hint)
                    }
                    Toggle("本机会话索引", isOn: Binding(get: { m.showsSessions }, set: m.showSessions))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!allowed)
                }
                if m.showsSessions && allowed {
                    POSFormRow(title: "上次更新", icon: "clock") {
                        Text(m.sessionLastSuccess?.formatted(date: .abbreviated, time: .standard) ?? "尚未更新")
                            .foregroundStyle(Color.hint)
                        Button(m.checkingSessions ? "更新中" : "立即更新") { m.refreshSessions() }
                            .buttonStyle(POSChoice()).disabled(m.checkingSessions)
                    }
                    POSFormRow(title: "只读会话", icon: "text.bubble") {
                        if m.unreadableSessions > 0 {
                            Text("\(m.unreadableSessions) 份来源暂不可读").foregroundStyle(POS.posTextWarning)
                        }
                        Button("查看全部") { m.browseSessions() }.buttonStyle(POSChoice())
                    }
                }
            }
            Text("在时间线显示本机 AI 会话的标题和时间。打开会话时才读取正文。")
                .font(.posControl).foregroundStyle(Color.hint).padding(.horizontal, POS.posSpace16)
        }
    }

    private func shortcut(_ title: String, _ icon: String, _ key: String) -> some View {
        POSFormRow(title: title, icon: icon) { Text(key).foregroundStyle(Color.hint) }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            login = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { m.error = error.localizedDescription }
    }
}

private struct MacIdleLockRow: View {
    @ObservedObject var timeout: AutoLock

    var body: some View {
        POSFormRow(title: "Mac 闲置后锁定", icon: "timer") {
            let choices = LockInterval.allCases
            POSValueMenu(label: "Mac 闲置后锁定", choices: choices.map(\.title), current: timeout.interval.title) {
                timeout.set(choices[$0])
            }
        }.help("按整台 Mac 的键盘、鼠标和触控板活动计时。切换应用时保持当前页面可见。")
    }
}
