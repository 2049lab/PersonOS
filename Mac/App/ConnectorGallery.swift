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
    @State var query = ""
    @State private var filter: Connector.Filter = .all
    @State private var purpose: AppCategory?
    @State private var selected: Connector?
    @ObservedObject var hub = HubStore.shared
    @State var market = HubBrowser()
    @State private var targetingMarket = false
    @State private var health = MacHealthStore.Summary()
    @FocusState private var searching: Bool

    @State private var position = ScrollPosition(edge: .top)
    private func browse(_ tab: Connector.Filter, purpose: AppCategory? = nil, search: String = "") {
        market.visible = false
        market.selectedID = nil
        filter = tab
        self.purpose = purpose
        query = search
        position.scrollTo(edge: .top)
    }

    var body: some View {
        let matches = filter.items(matching: query, category: purpose)
        let devices = filter.devices(matching: query)
        let profiles = hub.entries.filter {
            (filter == .all || filter == .apps) && (purpose == nil || purpose == .documents) &&
            $0.folderProfile && $0.installed && $0.matchesMarket(query)
        }
        VStack(spacing: 0) {
            header
                .padding(.horizontal, POS.posSpace32)
                .padding(.top, POS.posSpace32)
            controls
                .padding(.horizontal, POS.posSpace32)
                .padding(.top, POS.posSpace16)
            if !market.visible && (filter == .apps || filter == .all) && !cloud.issue.isEmpty && selected == nil {
                Text(cloud.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                    .padding(.horizontal, POS.posSpace32)
            }
            if market.visible {
                marketContent
            } else if permissions.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if matches.isEmpty && devices.isEmpty && profiles.isEmpty {
                empty
            } else {
                directory(matches, devices: devices, profiles: profiles)
            }
        }
        .frame(maxWidth: 1100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .posCanvas()
        .onChange(of: m.requestedConnector, initial: true) { _, target in
            guard let target else { return }
            m.requestedConnector = nil
            guard Connector.all.contains(target) else { return }
            browse(.apps, search: target.name)
            selected = target
        }
        .onAppear { hub.start() }
        .onChange(of: m.connectorFindFocus) { _, _ in searching = true }
        .onChange(of: query) { _, value in
            if !value.isEmpty { market.selectedID = nil }
        }
        .onChange(of: marketSources.map(\.id)) { _, ids in
            if let id = market.sourceID, !ids.contains(id) { market.sourceID = nil }
        }
        .task(id: permissions["agents"]) {
            if permissions["agents"] == true { await sync.discover() }
        }
        .overlay {
            if targetingMarket {
                RoundedRectangle(cornerRadius: POS.posRadiusGroup)
                    .strokeBorder(Color.iris, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !hub.busy, !market.managing, market.review == nil,
                  urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            inspect(url)
            return true
        } isTargeted: { targetingMarket = $0 }
        .sheet(isPresented: $market.managing) {
            HubSourceManager(hub: hub) { id in
                showMarket()
                market.sourceID = id
            }.preferredColorScheme(.light)
        }
        .sheet(item: $market.review) { change in
            HubReviewView(change: change) {
                market.review = nil
                apply(change)
            }.preferredColorScheme(.light)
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

    func showMarket(selection: String? = nil) {
        market.visible = true
        market.selectedID = selection
        market.installedOnly = false
        market.sourceID = nil
        query = ""
        purpose = nil
        market.position.scrollTo(edge: .top)
    }

    func open(_ destination: HubDestination) {
        switch destination {
        case .agents: browse(.agents)
        case .fileImport: m.showImport = true
        case .settings(let item):
            guard Connector.all.contains(item) else { return }
            cloud.clearIssue()
            selected = item
        }
    }

    private var header: some View {
        HStack(spacing: POS.posSpace12) {
            Text(SectionID.sources.rawValue).font(.system(size: 22, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            search
            if hub.busy || (!market.visible && sync.scanning) {
                ProgressView().controlSize(.small).frame(width: POS.posSizeBadge)
            } else {
                POSIconButton(symbol: "arrow.clockwise", label: market.visible ? "刷新插件源" : "重新查找本机连接器") {
                    Task {
                        if market.visible { await hub.refresh() }
                        else {
                            if permissions["agents"] == true { await sync.discover() }
                            if let snapshot = try? await MacHealthStore.shared.summary() { health = snapshot }
                        }
                    }
                }
            }
            Menu {
                Button("浏览插件市场") { showMarket() }
                Button("本地安装…") { if let url = HubPicker.choose(.package) { inspect(url) } }
                Divider()
                Button("添加或管理插件源…") { hub.clearIssue(); market.managing = true }
            } label: {
                HStack(spacing: 6) {
                    Text("添加").font(.system(size: 14, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white).padding(.horizontal, 14).frame(height: POS.posSizeButton)
                .background(Color.ink, in: Capsule()).contentShape(Capsule())
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(hub.busy).accessibilityLabel("添加插件")
        }.frame(height: POS.posSizeButton)
    }

    private var controls: some View {
        let tabs = Connector.Filter.choices
        return HStack(spacing: POS.posSpace12) {
            POSSegments(labels: tabs.map(\.title) + ["插件市场"],
                        selected: market.visible ? tabs.count : tabs.firstIndex(of: filter) ?? 0,
                        width: Connector.Filter.width, capsule: true) { index in
                if index == tabs.count { showMarket() }
                else if market.visible || tabs[index] != filter || purpose != nil { browse(tabs[index]) }
            }
            Spacer(minLength: 0)
            if market.visible {
                marketFilters
            } else {
                galleryFilters
            }
        }.lineLimit(1)
    }

    @ViewBuilder private var galleryFilters: some View {
        Group {
            if let purpose {
                Button {
                    self.purpose = nil
                    position.scrollTo(edge: .top)
                } label: {
                    HStack(spacing: 6) {
                        Text(purpose.title)
                        Image(systemName: "xmark").font(.caption2)
                    }.font(.posControl).padding(.horizontal, 10).frame(height: POS.posSizeBadge)
                        .background(Color.soft, in: Capsule())
                }.help("清除筛选")
            }
            if filter == .all || filter == .apps {
                CloudAccountMenu(cloud: cloud)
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
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.posSection).foregroundStyle(Color.hint)
                .frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                .contentShape(Rectangle())
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
        .accessibilityLabel("筛选应用").help("按用途筛选应用")
    }

    private var placeholder: String {
        if market.visible { return "搜索插件" }
        return switch filter {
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

    let columns = Array(repeating: GridItem(.flexible(), spacing: POS.posSpace32), count: 2)

    private func directory(_ visible: [Connector], devices: [SmartHardware], profiles: [HubEntry]) -> some View {
        let sections = Dictionary(grouping: visible, by: \.category)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: POS.posSpace32) {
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
                    let apps = sections[category] ?? []
                    let installed = category == .documents ? profiles : []
                    if !apps.isEmpty || !installed.isEmpty {
                        group(.apps, items: apps, category: category, profiles: installed)
                    }
                }
            }
            .padding(.horizontal, POS.posSpace24)
            .padding(.top, POS.posSpace20).padding(.bottom, POS.posSpace32)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .onChange(of: query) { _, _ in position.scrollTo(edge: .top) }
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

    private func group(_ tab: Connector.Filter, items: [Connector], category: AppCategory? = nil,
                       profiles: [HubEntry] = []) -> some View {
        let sample = filter == .all && query.isEmpty && items.count + profiles.count > 6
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
                ForEach(profiles.prefix(sample ? max(0, 6 - items.count) : profiles.count)) { entry in
                    Button {
                        showMarket(selection: entry.id)
                    } label: {
                        HStack(spacing: POS.posSpace12) {
                            HubBadge(item: entry, size: POS.posSizeTile)
                            VStack(alignment: .leading, spacing: POS.posSpace4) {
                                Text(entry.marketName).font(.posTitle)
                                Text(entry.active ? (entry.status.isEmpty ? "正在采集" : entry.status) : "选择文件夹")
                                    .font(.posControl).foregroundStyle(Color.muted)
                            }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: entry.active ? "ellipsis" : "plus")
                                .font(.posTitle).frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
                        }
                        .padding(.horizontal, POS.posSpace8)
                        .frame(maxWidth: .infinity, minHeight: POS.posSizeEntry, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(ConnectorTileStyle())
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
        } else if item == .health { health.lastContact == nil && health.lastReceived == nil }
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
            if wechat.needsReconnect { return ("需要重新连接", POS.posTextWarning) }
            if !wechat.issue.isEmpty { return ("需要检查", POS.posTextWarning) }
            if !wechat.connected { return (WeChatImport.available ? "已导入本机" : "微信聊天记录", nil) }
            return wechat.paused ? ("已连接 · 未同步", nil) : ("已连接", POS.posTextSuccess)
        case .hi, .redoc:
            let link = item == .hi ? hi : redoc
            if !link.issue.isEmpty { return ("需要检查", POS.posTextWarning) }
            if link.source.worker == nil { return ("未安装组件 · 同步已暂停", nil) }
            if link.needsReconnect { return ("需要重新连接", POS.posTextWarning) }
            if link.connected { return link.paused ? ("已暂停", POS.posTextWarning) : ("已连接", POS.posTextSuccess) }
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
