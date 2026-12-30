import AppKit
import ServiceManagement
import SwiftUI

private let controls: [(String, String)] = [
    ("通用", "gearshape"), ("快捷键", "command"), ("数据与存储", "internaldrive"), ("隐私", "lock"),
    ("分析模型", "slider.horizontal.3"), ("会话整理", "text.bubble"), ("关于", "info.circle"),
]

private struct FileVaultStatus: View {
    @Environment(\.appearsActive) private var active
    @State private var state: FileVaultState?

    var body: some View {
        Group {
            switch state {
            case .enabled:
                Label("已开启", systemImage: "checkmark.circle").foregroundStyle(POS.posTextSuccess)
            case .disabled:
                Text("未开启 · 可选").foregroundStyle(Color.hint)
            case .unknown:
                Text("状态未知 · 可选").foregroundStyle(Color.hint)
            case nil:
                Text("正在检查…").foregroundStyle(Color.hint)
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
    static let assistantIndex = 4
    static let sessionIndexKey = 5
    static let accessTabs = ["AI 与设备", "访问权限"]
    static let auditTabs = ["授权记录", "访问记录"]
    static let tabWidth: CGFloat = 88
    @EnvironmentObject private var pa: PASettings
    @ObservedObject var m: PersonModel
    @State private var detailPosition = ScrollPosition(edge: .top)
    @State private var permissions = [String: Bool]()
    @State private var selectedTab = 0
    @State private var login = SMAppService.mainApp.status == .enabled
    @AppStorage("poShortcut") private var hot = 0
    @AppStorage("personos.search.showQuickNote") private var showQuickNote = false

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
            let changesSessions = key == "agents" || key == "chat"
            if changesSessions { m.sessionOrganizer.pauseForChange() }
            defer { if changesSessions { m.sessionOrganizer.retry() } }
            do {
                try await m.local.access(key, enable: value)
                permissions[key] = value
                if key == "chat" && !value { pa.setExcerpts(false) }
                if key == "files" { m.folders.resume() }
                if key == "agents" { m.refreshSessions(); await m.agents.resume() }
                m.reload()
            } catch { m.error = error.localizedDescription }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if m.page == .access || m.page == .audit {
                accessAndAudit
            } else if m.page == .sources {
                ConnectorGallery(m: m, folders: m.folders, sync: m.agents, cloud: m.cloud, hi: m.hi, wechat: m.wechat, redoc: m.redoc, permissions: $permissions, allow: allow)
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

    private var accessAndAudit: some View {
        let audit = m.page == .audit
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            POSPageHeader(m.page.rawValue) {
                POSSegments(labels: audit ? Self.auditTabs : Self.accessTabs, selected: selectedTab, width: Self.tabWidth) {
                    selectedTab = $0
                }
            } actions: {
                Button(audit ? "管理授权" : "查看审计") { m.route(audit ? .access : .audit) }
                    .buttonStyle(POSChoice())
            }
            ScrollView {
                if audit {
                    if selectedTab == 0 {
                        AccessHistoryView(access: m.localAccess, cloud: m.hosted, findFocus: m.auditFindFocus)
                    } else {
                        AccessLogView(access: m.localAccess, revision: m.revision, findFocus: m.auditFindFocus, open: m.open)
                    }
                } else if selectedTab == 0 {
                    AccessSettings(access: m.localAccess, cloud: m.hosted, apple: m.appleSync)
                } else {
                    sourceControls
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollPosition($detailPosition)
            .onChange(of: selectedTab) { _, _ in detailPosition.scrollTo(edge: .top) }
            .onChange(of: m.auditFindFocus) { _, _ in detailPosition.scrollTo(edge: .top) }
            .padding(POS.posSpace24).posCanvas()
        }
    }

    private var sourceControls: some View {
        POSFormGroup {
            sourceToggle("browser", "浏览器插件", "globe", "允许浏览器保存和读取剪藏。")
            sourceToggle("chat", "外部资料分析", "doc.text.magnifyingglass", "允许文件夹分析、洞察和已单独授权的会话整理。重新开启会恢复此前授权的会话发送。本机搜索可独立使用。")
            sourceToggle("media", "本地照片与视频", "photo.on.rectangle", "读取已导入这台 Mac 的照片与视频。")
            sourceToggle("files", "文件与录音", "folder", "将手动选择的文件和录音复制到本机原件库。")
            sourceToggle("agents", "本地 AI 会话", "bubble.left.and.bubble.right", "允许索引、导入会话和同步已连接的 Agent。暂停后保留已有记录。")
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

    private var accessLinks: some View {
        Group {
            POSNavigationRow(title: SectionID.access.rawValue, icon: SectionID.access.icon) { m.route(.access) }
            POSNavigationRow(title: SectionID.audit.rawValue, icon: SectionID.audit.icon) { m.route(.audit) }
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
                        .toggleStyle(.switch).labelsHidden().controlSize(.small).disabled(Library.separateInstall)
                }
                ApprovalStyleRow(access: m.localAccess)
                AutomaticReadRow(access: m.localAccess)
            }
            POSFormGroup {
                POSNavigationRow(title: "全局搜索", icon: "command", value: Library.separateInstall ? "关闭" : HotKeys.names[hot]) { m.settingsKey = 1 }
                POSNavigationRow(title: "桌面小组件", icon: "rectangle.grid.2x2", value: "隐私选项") { m.settingsKey = 3 }
                POSNavigationRow(title: SectionID.sources.rawValue, icon: SectionID.sources.icon) { m.route(.sources) }
                accessLinks
            }
        case 1:
            POSFormGroup {
                POSFormRow(title: "全局搜索", icon: "command") {
                    POSValueMenu(label: "全局搜索", choices: HotKeys.names, current: Library.separateInstall ? "关闭" : HotKeys.names[hot]) {
                        m.setHotKey?($0)
                    }.disabled(Library.separateInstall)
                }
                POSFormRow(title: "在全局搜索中显示随手记", icon: "square.and.pencil") {
                    Toggle("在全局搜索中显示随手记", isOn: $showQuickNote)
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            POSFormGroup {
                shortcut("立即锁定", "lock", "⌘ L")
                shortcut("新建手记", "square.and.pencil", "⌘ N")
                shortcut("时间线", "clock", "⌘ 1")
                shortcut("记忆", SectionID.memory.icon, "⌘ 2")
                shortcut("搜索", "magnifyingglass", "⌘ F")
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
                }.help("草稿、手动整理的记忆、本机偏好和操作日志。")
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
                accessLinks
            }
        case 3:
            if let lock = m.appLock {
                MacLockSettings(timeout: lock.timeout)
            }
            POSFormGroup {
                POSFormRow(title: "应用锁", icon: "lock") {
                    Button("立即锁定") { m.lockNow?() }.buttonStyle(POSChoice())
                }
                POSFormRow(title: m.appLock?.method == .system ? "macOS 系统验证" : "触控 ID",
                           icon: m.appLock?.method == .system ? "lock.shield" : "touchid") {
                    Text("首次打开及手动锁定后验证").foregroundStyle(Color.hint)
                }
                POSFormRow(title: "文件保险箱 (FileVault)", icon: "internaldrive") {
                    FileVaultStatus()
                }
            }
            POSFormGroup {
                POSFormRow(title: "桌面小组件", icon: "rectangle.grid.2x2") {
                    Text("仅显示数量和时段").foregroundStyle(Color.hint)
                }
                accessLinks
            }
        case Self.assistantIndex:
            PAConfigurationView { m.settingsKey = Self.sessionIndexKey }
        case Self.sessionIndexKey:
            SessionOrganizerSettings(owner: m, organizer: m.sessionOrganizer, permissions: permissions)
            SourceActivityStatus(stories: m.timeStories)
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

struct MacLockSettings: View {
    @ObservedObject var timeout: AutoLock
    @State private var editing = false

    var body: some View {
        POSFormGroup {
            POSFormRow(title: "本机解锁预设", icon: "lock.open") {
                Text(timeout.policy.preset).foregroundStyle(Color.hint)
                Button("选择预设") { editing = true }.buttonStyle(POSChoice())
            }
            POSFormRow(title: "随 Mac 解锁", icon: "laptopcomputer") {
                let choices = DeviceUnlock.allCases
                POSValueMenu(label: "随 Mac 解锁", choices: choices.map(\.title), current: timeout.policy.device.title) {
                    update(.init(device: choices[$0], idle: timeout.interval))
                }
            }.help("8 小时从上次验证身份并解锁 PersonOS 时开始计算。")
            POSFormRow(title: "Mac 闲置后锁定", icon: "timer") {
                let choices = LockInterval.allCases
                POSValueMenu(label: "Mac 闲置后锁定", choices: choices.map(\.title), current: timeout.interval.title) {
                    update(.init(device: timeout.policy.device, idle: choices[$0]))
                }
            }
            POSFormRow(title: "锁屏或休眠时锁定", icon: "moon") {
                Text("始终").foregroundStyle(Color.hint)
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
            Text("本机解锁预设").font(.system(size: 20, weight: .semibold))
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
                            Text("闲置 \(policy.idle.title) 后锁定").foregroundStyle(Color.hint)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(selected ? Color.iris.opacity(0.08) : Color.white, in: shape)
                            .overlay(shape.strokeBorder(selected ? Color.iris : POS.posLineLight))
                            .contentShape(shape)
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            VStack(spacing: 10) {
                HStack {
                    Text("随 Mac 解锁")
                    Spacer()
                    previous(current.device.title, choice.device.title)
                    let modes = DeviceUnlock.allCases
                    POSValueMenu(label: "随 Mac 解锁", choices: modes.map(\.title), current: choice.device.title) {
                        choice.device = modes[$0]
                    }
                }
                Rule()
                HStack {
                    Text("Mac 闲置后锁定")
                    Spacer()
                    previous(current.idle.title, choice.idle.title)
                    let times = LockInterval.allCases
                    POSValueMenu(label: "Mac 闲置后锁定", choices: times.map(\.title), current: choice.idle.title) {
                        choice.idle = times[$0]
                    }
                }
            }
            HStack {
                if choice.preset == "自定义" { Text("自定义").foregroundStyle(Color.hint) }
                Spacer()
                Button("取消") { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button("应用更改") { apply(choice) }.buttonStyle(POSChoice(primary: true))
                    .disabled(choice == current)
            }
        }.font(.posControl).foregroundStyle(Color.ink).padding(26).frame(width: 576).background(.white)
    }

    private func summary(_ device: DeviceUnlock) -> String {
        switch device {
        case .always: "始终随 Mac 解锁"
        case .eightHours: "8 小时内随 Mac 解锁"
        case .off: "每次验证身份后解锁"
        }
    }

    @ViewBuilder private func previous(_ from: String, _ to: String) -> some View {
        if from != to {
            Text(from).foregroundStyle(Color.hint)
            Image(systemName: "arrow.right").foregroundStyle(Color.hint)
        }
    }
}
