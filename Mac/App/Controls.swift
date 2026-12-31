import AppKit
import ServiceManagement
import SwiftUI

enum SettingsPane: CaseIterable {
    case general, shortcuts, storage, privacy, devices, permissions, analysis, advanced, about

    var title: String {
        switch self {
        case .general: String(localized: "通用")
        case .shortcuts: String(localized: "快捷键")
        case .storage: String(localized: "数据与存储")
        case .privacy: String(localized: "隐私")
        case .devices: String(localized: "AI 与设备")
        case .permissions: String(localized: "访问权限")
        case .analysis: String(localized: "分析模型")
        case .advanced: String(localized: "高级")
        case .about: String(localized: "关于")
        }
    }

    var icon: String {
        switch self {
        case .general: "gearshape"
        case .shortcuts: "command"
        case .storage: "internaldrive"
        case .privacy: "lock"
        case .devices: "desktopcomputer"
        case .permissions: "hand.raised"
        case .analysis: "slider.horizontal.3"
        case .advanced: "wrench.and.screwdriver"
        case .about: "info.circle"
        }
    }
}

private struct FileVaultStatus: View {
    @Environment(\.appearsActive) private var active
    @State private var state: FileVaultState?

    var body: some View {
        Group {
            switch state {
            case .enabled:
                Label(String(localized: "已开启"), systemImage: "checkmark.circle").foregroundStyle(POS.posTextSuccess)
            case .disabled:
                Text(String(localized: "未开启 · 可选")).foregroundStyle(Color.hint)
            case .unknown:
                Text(String(localized: "状态未知 · 可选")).foregroundStyle(Color.hint)
            case nil:
                Text(String(localized: "正在检查…")).foregroundStyle(Color.hint)
            }
        }
        .task(id: active) {
            guard active || state == nil else { return }
            let result = await Task.detached(priority: .utility) { FileVaultState.read() }.value
            if !Task.isCancelled { state = result }
        }
    }
}

struct ControlCenterView: View {
    static let auditTabs = [String(localized: "审批记录"), String(localized: "访问记录")]
    static let tabWidth: CGFloat = 88
    @EnvironmentObject private var pa: PASettings
    @ObservedObject var m: PersonModel
    @State private var privateLinks = false
    @State private var detailPosition = ScrollPosition(edge: .top)
    @State private var permissions = [String: Bool]()
    @State private var login = !Library.separateInstall && SMAppService.mainApp.status == .enabled
    @AppStorage("poShortcut") private var hot = 0

    private var globalShortcut: String {
        guard !Library.separateInstall, HotKeys.names.indices.contains(hot) else { return String(localized: "关") }
        return HotKeys.names[hot]
    }

    private func refresh() async {
        guard m.page != .audit else { return }
        do {
            let latest = try await m.local.sourcePermissions()
            if !Task.isCancelled { permissions = latest }
        } catch {
            if !Task.isCancelled { m.error = error.localizedDescription }
        }
    }

    private func allow(_ key: String, _ value: Bool) {
        Task {
            do {
                try await m.local.access(key, enable: value)
                permissions[key] = value
                if key == "chat" && !value { pa.setExcerpts(false) }
                if key == "files" {
                    m.folders.resume()
                    m.appActivity.refreshPermission()
                    m.planner.refreshPermission()
                    m.connections.refreshPermission()
                }
                if key == "agents" { m.refreshSessions(); await m.agents.resume() }
                m.reload()
            } catch { m.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if m.page == .audit {
                audit
            } else if m.page == .sources {
                ConnectorGallery(m: m, folders: m.folders, appActivity: m.appActivity, planner: m.planner, connections: m.connections,
                                 sync: m.agents, cloud: m.cloud, hi: m.hi, wechat: m.wechat, redoc: m.redoc,
                                 permissions: $permissions, allow: allow)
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
                    .onChange(of: m.settingsPane) { _, _ in
                        detailPosition.scrollTo(edge: .top)
                    }
                }
            }
        }.task(id: m.revision) { await refresh() }
    }

    private var side: some View {
        POSDirectoryRows {
            ForEach(SettingsPane.allCases, id: \.self) { pane in
                Button {
                    m.settingsPane = pane
                } label: {
                    HStack(spacing: POS.posSpace12) {
                        Image(systemName: pane.icon).font(.posTitle).frame(width: POS.posSizeButton)
                        Text(pane.title)
                        Spacer()
                    }
                    .font(.posControl).foregroundStyle(m.settingsPane == pane ? Color.ink : Color.hint)
                    .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeHeader)
                    .posSelection(m.settingsPane == pane, sliding: true)
                }.buttonStyle(POSNavigationButton()).accessibilityAddTraits(m.settingsPane == pane ? .isSelected : [])
            }
        }
    }

    private var audit: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            POSPageHeader(SectionID.audit.title) {
                POSSegments(labels: Self.auditTabs, selected: m.showingAccessLog ? 1 : 0, width: Self.tabWidth) {
                    m.showingAccessLog = $0 == 1
                }
            } actions: {
                Button(String(localized: "管理授权")) { m.openSettings(.devices) }
                    .buttonStyle(POSChoice())
            }
            ScrollView {
                if m.showingAccessLog {
                    AccessLogView(access: m.localAccess, revision: m.revision, findFocus: m.auditFindFocus, open: m.open)
                } else {
                    AccessHistoryView(access: m.localAccess, cloud: m.hosted, findFocus: m.auditFindFocus)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($detailPosition)
            .onChange(of: m.showingAccessLog) { _, _ in detailPosition.scrollTo(edge: .top) }
            .onChange(of: m.auditFindFocus) { _, _ in detailPosition.scrollTo(edge: .top) }
            .padding(POS.posSpace24).posCanvas()
        }
    }

    private var sourceControls: some View {
        POSFormGroup {
            if !Library.separateInstall {
                sourceToggle("browser", String(localized: "浏览器插件"), "globe", String(localized: "允许浏览器保存和读取剪藏。"))
            }
            sourceToggle("chat", String(localized: "外部资料分析"), "doc.text.magnifyingglass", String(localized: "允许分析文件夹，以及在确认后将所选摘录发给模型生成洞察。本机搜索和云应用预览可独立使用。"))
            sourceToggle("media", String(localized: "本地照片与视频"), "photo.on.rectangle", String(localized: "读取已导入这台 Mac 的照片与视频。"))
            sourceToggle("files", String(localized: "文件与录音"), "folder", String(localized: "允许文件和录音写入原件库。应用时长、日历和提醒事项需在连接器中分别开启。"))
            sourceToggle("agents", String(localized: "本地 AI 会话"), "bubble.left.and.bubble.right", String(localized: "暂停内置会话的索引、导入和同步，保留已有记录。Cursor、TRAE 和 GitHub Copilot 需在「Agent 会话」中分别停用。"))
        }
    }

    private func sourceToggle(_ key: String, _ title: String, _ icon: String, _ detail: String) -> some View {
        Toggle(isOn: Binding(get: { permissions[key] == true }, set: { allow(key, $0) })) {
            HStack(spacing: POS.posSpace12) {
                Image(systemName: icon).font(.posTitle).foregroundStyle(Color.hint)
                    .frame(width: POS.posSpace20).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(title).font(.posBody)
                    Text(detail).font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.small)
        .disabled(permissions[key] == nil)
        .padding(.vertical, POS.posSpace12)
    }

    @ViewBuilder private var preferences: some View {
        if m.settingsPane != .analysis {
            HStack(spacing: POS.posSpace12) {
                POIcon(icon: m.settingsPane.icon, fill: POS.posSurfaceSubtle, size: POS.posSizeHeader)
                Text(m.settingsPane.title).font(.posSection)
            }
        }
        switch m.settingsPane {
        case .general:
            POSFormGroup {
                POSFormRow(title: String(localized: "登录时启动"), icon: "power") {
                    Toggle(String(localized: "登录时启动"), isOn: Binding(get: { login }, set: setLogin))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(Library.separateInstall)
                }
            }
            POSFormGroup {
                POSNavigationRow(title: String(localized: "快捷浮窗"), icon: "command", value: globalShortcut) { m.settingsPane = .shortcuts }
                POSNavigationRow(title: String(localized: "桌面小组件"), icon: "rectangle.grid.2x2", value: String(localized: "隐私选项")) { m.settingsPane = .privacy }
                POSNavigationRow(title: SectionID.sources.title, icon: SectionID.sources.icon) { m.route(.sources) }
            }
        case .shortcuts:
            POSFormGroup {
                POSFormRow(title: String(localized: "全局快捷键"), icon: "command") {
                    POSValueMenu(label: String(localized: "全局快捷键"), choices: HotKeys.names, current: globalShortcut) {
                        if !Library.separateInstall { m.setHotKey?($0) }
                    }.disabled(Library.separateInstall)
                }
                POSFormRow(title: String(localized: "在快捷浮窗中显示记录"), icon: "square.and.pencil") {
                    Toggle(String(localized: "在快捷浮窗中显示记录"), isOn: $m.quickRecordingEnabled)
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            }
            POSFormGroup {
                shortcut(String(localized: "立即锁定"), "lock", "⌘ L")
                shortcut(String(localized: "新建手记"), "square.and.pencil", "⌘ N")
                shortcut(String(localized: "时间线"), "clock", "⌘ 1")
                shortcut(String(localized: "记忆中的洞察"), SectionID.memory.icon, "⌘ 2")
                shortcut(String(localized: "搜索"), "magnifyingglass", "⌘ F")
                shortcut(String(localized: "保存记录"), "checkmark", "⌘ Return")
                shortcut(String(localized: "时间线缩放"), "plus.magnifyingglass", "⌘ + / −")
            }
        case .storage:
            POSFormGroup {
                POSFormRow(title: String(localized: "本机原件库"), icon: "internaldrive") {
                    Button(String(localized: "在访达中显示")) { m.openOriginals() }.buttonStyle(POSChoice())
                }.help(String(localized: "Kristal 保管手记、剪藏、导入会话与文件。请在应用内管理原件。"))
                POSFormRow(title: String(localized: "应用数据"), icon: "folder") {
                    Button(String(localized: "在访达中显示")) { NSWorkspace.shared.open(Library.support) }.buttonStyle(POSChoice())
                }.help(String(localized: "草稿、手动整理的记忆、本机偏好和操作日志。"))
                POSFormRow(title: String(localized: "已导入的照片与视频"), icon: "photo.on.rectangle") {
                    Button(String(localized: "重新读取")) {
                        m.reload()
                        m.notify(String(localized: "已请求刷新"))
                    }.buttonStyle(POSChoice()).disabled(permissions["media"] != true)
                    Button(String(localized: "在访达中显示")) { m.openMedia() }.buttonStyle(POSChoice())
                }.help(String(localized: "只读取已导入这台 Mac 的本地副本。"))
            }
            sessionIndex
        case .privacy:
            if let lock = m.appLock {
                MacLockSettings(timeout: lock.timeout)
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.1password.1password") != nil {
                    POSFormGroup {
                        POSNavigationRow(title: String(localized: "1Password 私人链接"), icon: "key") { privateLinks = true }
                    }
                    .sheet(isPresented: $privateLinks) { PrivateItemLinksPanel().environmentObject(lock) }
                    .onChange(of: lock.phase) { _, phase in if phase != .unlocked { privateLinks = false } }
                }
            }
            POSFormGroup {
                POSFormRow(title: String(localized: "应用锁"), icon: "lock") {
                    Button(String(localized: "立即锁定")) { m.lockNow?() }.buttonStyle(POSChoice())
                }
                POSFormRow(title: String(localized: "触控 ID"), icon: "touchid") {
                    Text(String(localized: "首次打开及手动锁定后验证")).foregroundStyle(Color.hint)
                }
                POSFormRow(title: String(localized: "文件保险箱 (FileVault)"), icon: "internaldrive") {
                    FileVaultStatus()
                }
            }
            POSFormGroup {
                POSFormRow(title: String(localized: "桌面小组件"), icon: "rectangle.grid.2x2") {
                    Text(String(localized: "仅显示数量和时段")).foregroundStyle(Color.hint)
                }
            }
        case .devices:
            if !Library.separateInstall {
                POSFormGroup {
                    ApprovalStyleRow(access: m.localAccess)
                    AutomaticReadRow(access: m.localAccess)
                }
                SyncStatusRow(host: m.localAccess.personalHost, sync: m.agents)
            }
            AccessSettings(access: m.localAccess, cloud: m.hosted, apple: m.appleSync)
        case .permissions:
            sourceControls
        case .analysis:
            PAConfigurationView()
        case .advanced:
            AdvancedRetrievalSettings {
                try await m.local.sourcePermissions()["chat"] == true
            }
        case .about:
            AppUpdateSettings()
        }
    }

    private var sessionIndex: some View {
        let allowed = permissions["agents"] == true
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            POSFormGroup {
                POSFormRow(title: String(localized: "本机会话索引"), icon: "bubble.left.and.bubble.right") {
                    if permissions["agents"] == false {
                        Text(String(localized: "访问已暂停")).foregroundStyle(Color.hint)
                    }
                    Toggle(String(localized: "本机会话索引"), isOn: Binding(get: { m.showsSessions }, set: m.showSessions))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!allowed)
                }
                if m.showsSessions && allowed {
                    POSFormRow(title: String(localized: "上次更新"), icon: "clock") {
                        Text(m.sessionLastSuccess?.formatted(date: .abbreviated, time: .standard) ?? String(localized: "尚未更新"))
                            .foregroundStyle(Color.hint)
                        Button(m.checkingSessions ? String(localized: "更新中") : String(localized: "立即更新")) { m.refreshSessions() }
                            .buttonStyle(POSChoice()).disabled(m.checkingSessions)
                    }
                    POSFormRow(title: String(localized: "只读会话"), icon: "text.bubble") {
                        if m.unreadableSessions > 0 {
                            Text(String(localized: "\(m.unreadableSessions.formatted()) 份来源暂不可读")).foregroundStyle(POS.posTextWarning)
                        }
                        Button(String(localized: "查看全部")) { m.browseSessions() }.buttonStyle(POSChoice())
                    }
                }
            }
            Text(String(localized: "索引只在时间线显示会话标题和时间。要让 AI 检索正文，请在连接器中同步会话或手动导入。"))
                .font(.posControl).foregroundStyle(Color.hint).padding(.horizontal, POS.posSpace16)
        }
    }

    private func shortcut(_ title: String, _ icon: String, _ key: String) -> some View {
        POSFormRow(title: title, icon: icon) { Text(key).foregroundStyle(Color.hint) }
    }

    private func setLogin(_ enabled: Bool) {
        guard !Library.separateInstall else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            login = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { m.error = error.localizedDescription }
    }
}

struct MacLockSettings: View {
    @ObservedObject var timeout: AutoLock
    @State private var editing = false

    var body: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "本机解锁预设"), icon: "lock.open") {
                Text(timeout.policy.preset).foregroundStyle(Color.hint)
                Button(String(localized: "选择预设")) { editing = true }.buttonStyle(POSChoice())
            }
            POSFormRow(title: String(localized: "随 Mac 解锁"), icon: "laptopcomputer") {
                let choices = DeviceUnlock.allCases
                POSValueMenu(label: String(localized: "随 Mac 解锁"), choices: choices.map(\.title), current: timeout.policy.device.title) {
                    update(.init(device: choices[$0], idle: timeout.interval))
                }
            }.help(String(localized: "8 小时从上次使用触控 ID 解锁 PersonOS 时开始计算。"))
            POSFormRow(title: String(localized: "Mac 闲置后锁定"), icon: "timer") {
                let choices = LockInterval.allCases
                POSValueMenu(label: String(localized: "Mac 闲置后锁定"), choices: choices.map(\.title), current: timeout.interval.title) {
                    update(.init(device: timeout.policy.device, idle: choices[$0]))
                }
            }
            POSFormRow(title: String(localized: "锁屏或休眠时锁定"), icon: "moon") {
                Text(String(localized: "始终")).foregroundStyle(Color.hint)
            }
        }.sheet(isPresented: $editing) {
            LockPolicyEditor(current: timeout.policy) { choice in
                editing = false
                update(choice)
            }
        }
    }

    private func update(_ policy: MacLockPolicy) {
        guard timeout.check() else { return }
        timeout.apply(policy)
    }
}

struct LockPolicyEditor: View {
    @Environment(\.dismiss) private var dismiss
    let current: MacLockPolicy
    let apply: (MacLockPolicy) -> Void
    @State private var choice: MacLockPolicy

    init(current: MacLockPolicy, selection: MacLockPolicy? = nil, apply: @escaping (MacLockPolicy) -> Void) {
        self.current = current
        self.apply = apply
        _choice = State(initialValue: selection ?? current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(String(localized: "本机解锁预设")).font(.system(size: 20, weight: .semibold))
            HStack(spacing: 10) {
                ForEach(MacLockPolicy.presets, id: \.self) { policy in
                    let selected = choice == policy
                    let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
                    Button { choice = policy } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(policy.preset).font(.system(size: 15, weight: .semibold))
                                Spacer()
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 16)).foregroundStyle(selected ? Color.iris : Color.muted)
                            }
                            Text(summary(policy.device)).foregroundStyle(Color.hint)
                            Text(String(localized: "闲置 \(policy.idle.title) 后锁定")).foregroundStyle(Color.hint)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color.iris.opacity(0.08) : Color.white, in: shape)
                            .overlay(shape.strokeBorder(selected ? Color.iris : POS.posLineLight))
                            .contentShape(shape)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            VStack(spacing: 10) {
                HStack {
                    Text(String(localized: "随 Mac 解锁"))
                    Spacer()
                    previous(current.device.title, choice.device.title)
                    let modes = DeviceUnlock.allCases
                    POSValueMenu(label: String(localized: "随 Mac 解锁"), choices: modes.map(\.title), current: choice.device.title) {
                        choice.device = modes[$0]
                    }
                }
                Rule()
                HStack {
                    Text(String(localized: "Mac 闲置后锁定"))
                    Spacer()
                    previous(current.idle.title, choice.idle.title)
                    let times = LockInterval.allCases
                    POSValueMenu(label: String(localized: "Mac 闲置后锁定"), choices: times.map(\.title), current: choice.idle.title) {
                        choice.idle = times[$0]
                    }
                }
            }
            HStack {
                if !MacLockPolicy.presets.contains(choice) { Text(String(localized: "自定义")).foregroundStyle(Color.hint) }
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(String(localized: "应用更改")) { apply(choice) }.buttonStyle(POSChoice(primary: true))
                    .disabled(choice == current)
            }
        }.font(.posControl).foregroundStyle(Color.ink).padding(26).frame(width: 576).background(.white)
    }

    private func summary(_ device: DeviceUnlock) -> String {
        switch device {
        case .always: String(localized: "始终随 Mac 解锁")
        case .eightHours: String(localized: "8 小时内随 Mac 解锁")
        case .off: String(localized: "每次用触控 ID 解锁")
        }
    }

    @ViewBuilder private func previous(_ from: String, _ to: String) -> some View {
        if from != to {
            Text(from).foregroundStyle(Color.hint)
            Image(systemName: "arrow.right").foregroundStyle(Color.hint)
        }
    }
}
