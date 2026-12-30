import SwiftUI

struct ConnectorGallery: View {
    @ObservedObject var m: PersonModel
    @ObservedObject var folders: FolderConnector
    @ObservedObject var sync: AgentSync
    @ObservedObject var cloud: CloudConnections
    @ObservedObject var hi: HiConnector
    @ObservedObject var wechat: HiConnector
    @ObservedObject var redoc: HiConnector
    @Binding var permissions: [String: Bool]
    let allow: (String, Bool) -> Void
    @State private var query = ""
    @State private var filter: Connector.Filter = .all
    @State private var purpose: AppCategory?
    @State private var selected: Connector?
    @State private var health = MacHealthStore.Summary()
    @State private var calendarAccess = "unknown"
    @State private var logout = false
    @State private var directOnly = false
    @FocusState private var searching: Bool

    @State private var position = ScrollPosition(edge: .top)
    private func browse(_ tab: Connector.Filter, purpose: AppCategory? = nil, search: String = "") {
        filter = tab
        self.purpose = purpose
        directOnly = false
        query = search
        position.scrollTo(edge: .top)
    }

    var body: some View {
        let matches = filter.items(matching: query, category: purpose, directOnly: directOnly)
        let devices = filter.devices(matching: query)
        VStack(spacing: 0) {
            header
                .padding(.horizontal, POS.posSpace32)
                .padding(.top, POS.posSpace32)
            controls
                .padding(.horizontal, POS.posSpace32)
                .padding(.top, POS.posSpace16)
            if filter == .apps && !cloud.issue.isEmpty && selected == nil {
                Text(cloud.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                    .padding(.horizontal, POS.posSpace32)
            }
            if permissions.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty && devices.isEmpty {
                empty
            } else {
                directory(matches, devices: devices)
            }
        }
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .posCanvas()
        .alert("退出 Composio？", isPresented: $logout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { cloud.signOut() }
        } message: {
            Text("将清除本机的 Composio 登录信息和关联列表，直连应用不受影响。可在来源应用中撤销授权。")
        }
        .onChange(of: m.requestedConnector, initial: true) { _, target in
            guard let target else { return }
            browse(.apps, search: target == .calendar ? "" : target.name)
            selected = target
            m.requestedConnector = nil
        }
        .onChange(of: m.connectorFindFocus) { _, _ in searching = true }
        .onChange(of: selected, initial: true) { _, _ in calendarAccess = AppleCalendarAccess.status() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            calendarAccess = AppleCalendarAccess.status()
        }
        .task(id: permissions["agents"]) {
            if permissions["agents"] == true { await sync.discover() }
        }
        .sheet(item: $selected) { item in
            if item == .folder {
                FolderConnectorView(connector: folders).preferredColorScheme(.light)
            } else {
                ConnectorDetail(item: item, m: m, sync: sync, permissions: $permissions, allow: allow)
                    .preferredColorScheme(.light)
            }
        }
    }

    private var header: some View {
        HStack(spacing: POS.posSpace12) {
            Text(SectionID.sources.rawValue).font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            search
            if filter == .all || filter == .agents {
                if sync.scanning {
                    ProgressView().controlSize(.small).frame(width: POS.posSizeBadge)
                } else {
                    POSIconButton(symbol: "arrow.clockwise", label: "重新查找本机 Agent") {
                        Task { await sync.discover() }
                    }.disabled(permissions["agents"] != true)
                }
            }
        }
        .frame(height: POS.posSizeButton)
    }

    private var controls: some View {
        let tabs = Connector.Filter.choices
        return HStack(spacing: POS.posSpace12) {
            POSSegments(labels: tabs.map(\.title), selected: tabs.firstIndex(of: filter) ?? 0,
                        width: Connector.Filter.width, capsule: true) {
                if tabs[$0] != filter || purpose != nil || directOnly { browse(tabs[$0]) }
            }
            Spacer(minLength: 0)
            if purpose != nil || directOnly {
                Button {
                    purpose = nil
                    directOnly = false
                    position.scrollTo(edge: .top)
                } label: {
                    HStack(spacing: 6) {
                        Text([purpose?.title, directOnly ? "直连" : nil].compactMap { $0 }.joined(separator: " · "))
                        Image(systemName: "xmark").font(.caption2)
                    }.font(.posControl).padding(.horizontal, 10).frame(height: POS.posSizeBadge)
                        .background(Color.soft, in: Capsule())
                }.help("清除筛选")
            }
            Button { m.route(.access) } label: {
                HStack(spacing: 5) {
                    Text(SectionID.access.rawValue)
                    Image(systemName: "arrow.up.right").font(.caption)
                }.font(.posControl).foregroundStyle(Color.hint)
            }
            if filter == .all || filter == .apps {
                Divider().frame(height: POS.posSpace16)
                categories
            }
        }.lineLimit(1)
    }

    private var categories: some View {
        Menu {
            Section("应用分类") {
                Picker("应用分类", selection: Binding(get: { purpose }, set: { next in
                    filter = .apps
                    purpose = next
                    position.scrollTo(edge: .top)
                })) {
                    Text("全部应用").tag(nil as AppCategory?)
                    ForEach(AppCategory.allCases, id: \.self) { category in
                        Text(category.title).tag(Optional(category))
                    }
                }.pickerStyle(.inline).labelsHidden()
            }
            Divider()
            Toggle("仅看可直连", isOn: Binding(get: { directOnly }, set: { on in
                filter = .apps
                directOnly = on
            }))
            if cloud.logins.contains("composio") {
                Divider()
                Button("退出 Composio") { logout = true }.disabled(cloud.busy != nil)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.posSection).foregroundStyle(Color.hint)
                .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                .contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .accessibilityLabel("筛选应用").help("按用途和连接方式筛选应用")
    }

    private var placeholder: String {
        switch filter {
        case .all: "搜索连接器"
        case .apps: "搜索应用"
        case .agents: "搜索 Agent"
        case .hardware: "搜索智能硬件"
        }
    }

    private var search: some View {
        HStack(spacing: POS.posSpace8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
            TextField(placeholder, text: $query)
                .textFieldStyle(.plain).focused($searching)
                .onExitCommand { query = ""; searching = false }
            if !query.isEmpty {
                Button { query = ""; searching = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.muted)
                }.accessibilityLabel("清除搜索")
            }
        }
        .font(.posControl).padding(.horizontal, POS.posSpace12)
        .frame(width: 240, height: POS.posSizeButton)
        .background(Color.white, in: Capsule())
        .overlay(Capsule().strokeBorder(searching ? POS.posLineFocus.opacity(POS.posOpacityFocus) : Color.ink.opacity(0.13)))
        .clipShape(Capsule())
    }

    private let columns = Array(repeating: GridItem(.flexible(), spacing: POS.posSpace32), count: 2)

    private func directory(_ visible: [Connector], devices: [SmartHardware]) -> some View {
        let waiting = queuedApps(in: visible)
        let pinned = Set(waiting.map(Connector.cloud))
        let sections = Dictionary(grouping: visible.filter { !pinned.contains($0) }, by: \.category)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: POS.posSpace32) {
                if !waiting.isEmpty { continueSetup(waiting) }
                if let agents = sections[nil] {
                    group(.agents, items: agents)
                }
                if !devices.isEmpty {
                    VStack(alignment: .leading, spacing: POS.posSpace12) {
                        if filter == .all {
                            sectionTitle(.hardware, canOpen: query.isEmpty)
                        }
                        LazyVGrid(columns: columns, spacing: POS.posSpace12) {
                            ForEach(devices, id: \.self) { device in
                                deviceTile(device)
                            }
                        }
                    }
                }
                ForEach(AppCategory.allCases, id: \.self) { category in
                    if let apps = sections[category] {
                        group(.apps, items: apps, category: category)
                    }
                }
            }
            .padding(.horizontal, POS.posSpace24)
            .padding(.top, POS.posSpace20).padding(.bottom, POS.posSpace32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .onChange(of: directOnly) { _, _ in position.scrollTo(edge: .top) }
        .onChange(of: query) { _, _ in position.scrollTo(edge: .top) }
    }

    private func queuedApps(in visible: [Connector]) -> [CloudApp] {
        guard !cloud.queued.isEmpty, query.isEmpty, purpose == nil, !directOnly,
              filter == .all || filter == .apps else { return [] }
        let apps = visible.compactMap { item -> CloudApp? in
            if case .cloud(let app) = item { return app }
            return nil
        }
        return cloud.queued.compactMap { id in apps.first { $0.slug == id } }
    }

    private func continueSetup(_ apps: [CloudApp]) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text("继续授权").font(.posSection.weight(.semibold))
                .padding(.leading, POS.posSpace8).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: POS.posSpace12) {
                ForEach(apps) { app in
                    HStack(spacing: POS.posSpace4) {
                        tile(.cloud(app))
                        POSIconButton(symbol: "xmark", label: "移除 \(app.name) 的授权提醒") {
                            cloud.dismissQueued(app.slug)
                        }.disabled(cloud.busy == app.slug)
                    }
                }
            }
        }
    }

    @ViewBuilder private func sectionTitle(_ tab: Connector.Filter, category: AppCategory? = nil, canOpen: Bool) -> some View {
        let title = category?.title ?? tab.title
        let text = Text(title).font(.posSection.weight(.semibold)).padding(.leading, POS.posSpace8)
            .frame(height: POS.posSpace24)
        if canOpen {
            Button { browse(tab, purpose: category) } label: {
                HStack(spacing: POS.posSpace8) {
                    text
                    Image(systemName: "chevron.right").font(.posMeta).foregroundStyle(Color.muted)
                }
            }.accessibilityLabel("查看全部" + title).accessibilityAddTraits(.isHeader)
        } else {
            text.accessibilityAddTraits(.isHeader)
        }
    }

    private func group(_ tab: Connector.Filter, items: [Connector], category: AppCategory? = nil) -> some View {
        let sample = filter == .all && query.isEmpty && items.count > 6
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            if filter == .all || (filter == .apps && purpose == nil) {
                sectionTitle(tab, category: category, canOpen: sample || (tab == .agents && query.isEmpty))
            }
            LazyVGrid(columns: columns, spacing: POS.posSpace12) {
                ForEach(items.prefix(sample ? 6 : items.count)) { item in
                    if item == .health {
                        tile(item).task {
                            while !Task.isCancelled {
                                if let snapshot = try? await MacHealthStore.shared.summary() { health = snapshot }
                                do { try await Task.sleep(for: .seconds(3)) } catch { break }
                            }
                        }
                    } else { tile(item) }
                }
            }
        }
    }

    private var empty: some View {
        VStack(spacing: POS.posSpace16) {
            Image(systemName: "magnifyingglass").font(.posPage).foregroundStyle(Color.muted)
            Text("没有匹配的结果").font(.posTitle)
            if filter != .all && !query.isEmpty {
                Button("在全部中搜索") { browse(.all, search: query) }.buttonStyle(POSChoice())
            } else {
                Button("查看全部") { browse(.all) }.buttonStyle(POSChoice())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func deviceTile(_ device: SmartHardware) -> some View {
        HStack(spacing: POS.posSpace12) {
            AppIcon(logo: device.logo, symbol: device.symbol, size: POS.posSizeTile, scale: 1)
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                Text(device.name).font(.posTitle)
                Text("暂未开放").font(.posControl).foregroundStyle(Color.muted)
            }.lineLimit(1)
        }
        .padding(.horizontal, POS.posSpace8)
        .frame(maxWidth: .infinity, minHeight: POS.posSizeEntry, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityHint(device.kind)
    }

    private func tile(_ item: Connector) -> some View {
        let active = item.enabled(permissions)
        let summary = summary(item, active: active)
        let canConnect = if case .agent(let agent) = item {
            active && sync.available(agent) && !sync.connected.contains(agent) && !sync.configuring.contains(agent)
        } else if case .cloud(let app) = item {
            !cloud.connected.contains(app.slug) && !cloud.pending.contains(app.slug)
        } else if item == .health { health.lastContact == nil && health.lastReceived == nil }
        else if item == .calendar { active && calendarAccess != "fullAccess" }
        else if item == .folder { folders.folders.isEmpty && active }
        else { (item == .wechat && !wechat.connected && !WeChatImport.available) || (item == .hi && !hi.connected) || (item == .redoc && !redoc.connected) }
        return Button { cloud.clearIssue(); selected = item } label: {
            HStack(spacing: POS.posSpace12) {
                item.icon(size: POS.posSizeTile)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(item.name).font(.posTitle).minimumScaleFactor(0.94)
                    HStack(spacing: 6) {
                        if let tint = summary.dot {
                            Circle().fill(tint).frame(width: 6, height: 6)
                        }
                        Text(summary.caption).font(.posControl).foregroundStyle(Color.muted)
                    }
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: canConnect ? "plus" : "ellipsis")
                    .font(.posTitle).foregroundStyle(Color.ink)
                    .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, POS.posSpace8)
            .frame(maxWidth: .infinity, minHeight: POS.posSizeEntry, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(ConnectorTileStyle())
        .accessibilityLabel(item.name).accessibilityValue(summary.caption)
    }

    private func summary(_ item: Connector, active: Bool) -> (caption: String, dot: Color?) {
        if !active {
            if case .agent(let agent) = item, sync.connected.contains(agent) {
                return ("已连接 · 同步已暂停", POS.posTextWarning)
            }
            return ("已暂停", POS.posTextWarning)
        }
        switch item {
        case .cloud(let app):
            if cloud.busy == app.slug { return ("正在连接", nil) }
            if cloud.pending.contains(app.slug) { return ("等待授权", POS.posTextWarning) }
            if cloud.queued.contains(app.slug) {
                return (app.direct == nil ? "待授权 · Composio" : "待授权 · 直连", nil)
            }
            if app.slug == "sayver" {
                return cloud.connected.contains(app.slug) ? ("已直连 SIT", POS.posTextSuccess) : ("直连 SIT · 事件与待办", nil)
            }
            let active = cloud.route(app)
            if cloud.connected.contains(app.slug) {
                return (active.direct == nil ? "已连接" : "已直连", POS.posTextSuccess)
            }
            return ((app.direct == nil ? "" : "直连 · ") + (app.preview ?? "账号授权"), nil)
        case .agent(let agent):
            if sync.configuring.contains(agent) { return (sync.plugins[agent]?.label ?? "正在配置", nil) }
            if sync.connected.contains(agent) {
                let progress = sync.progress[agent] ?? AgentProgress()
                if !progress.issue.isEmpty { return ("同步异常", POS.posTextWarning) }
                return ("已开启正文同步", POS.posTextSuccess)
            }
            guard let discovery = sync.discoveries[agent] else { return ("正在查找", nil) }
            if discovery.unreadable { return ("无法读取", POS.posTextWarning) }
            if m.previewAgents.contains(agent) { return ("只读预览", nil) }
            return (discovery.present ? "在这台 Mac 上发现" : "未在本机发现", nil)
        case .wechat:
            if !wechat.issue.isEmpty { return ("需要检查", POS.posTextWarning) }
            if !wechat.connected { return (WeChatImport.available ? "已导入本机" : "微信聊天记录", nil) }
            return wechat.paused ? ("已连接 · 未同步", nil) : ("已连接", POS.posTextSuccess)
        case .hi, .redoc:
            let link = item == .hi ? hi : redoc
            if !link.issue.isEmpty { return ("需要检查", POS.posTextWarning) }
            if link.connected { return ("已连接", POS.posTextSuccess) }
            return (item == .hi ? "自动同步聊天消息" : "按空间同步文档", nil)
        case .health:
            if health.batch != nil { return ("正在同步", POS.posTextSuccess) }
            if health.receiving { return ("刚刚收到更新", POS.posTextSuccess) }
            if let date = health.lastReceived {
                return ("上次接收 " + date.formatted(date: .numeric, time: .shortened), nil)
            }
            return (health.lastContact == nil ? "从 iPhone 同步" : "等待健康记录", nil)
        case .folder: return (folders.status, folders.folders.isEmpty ? nil : (folders.issue.isEmpty ? POS.posTextSuccess : POS.posTextWarning))
        case .browser: return ("Chrome、Dia 扩展", nil)
        case .calendar:
            return (AppleCalendarAccess.label(calendarAccess), calendarAccess == "fullAccess" ? POS.posTextSuccess : nil)
        }
    }
}

private struct ConnectorTileStyle: ButtonStyle {
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: POS.posRadiusCard)
                .fill(Color.ink.opacity(!enabled ? 0 : configuration.isPressed ? 0.07 : hovered ? 0.035 : 0)))
            .onHover { hovered = $0 }
    }
}
