import CoreImage
import SwiftUI

struct PersonalHostRow: View {
    @ObservedObject var personalHost: PersonalHostGateway
    var body: some View {
        POSFormGroup {
            POSNavigationRow(title: String(localized: "个人主机"), icon: "desktopcomputer",
                             value: personalHost.config.upstream?.name ?? (personalHost.config.hosting ? String(localized: "这台 Mac") : String(localized: "未连接"))) {
                personalHost.presenting = true
            }
        }
    }
}

struct PersonalHostSettings: View {
    @ObservedObject var personalHost: PersonalHostGateway
    @ObservedObject var sync: AgentSync
    let open: () -> Void
    @State private var mode = 0
    @State private var address = ""
    @State private var discovery: PersonalHostNetwork?
    @State private var bindAddress: String?
    @State private var addresses = [PersonalHostNetwork.LocalAddress]()
    @State private var background = false
    @State private var phone = false
    @State private var permissions = Set<PersonalHostRight>([.browse])
    @State private var code = ""
    @State private var copied = false
    @State private var mcp = false
    @State private var sources = Set<LocalAgent>()
    @State private var clipScope: PersonalHostClipScope?
    @State private var sourceScopes = [PersonalHostSource: PersonalHostSourceScope]()
    @State private var busy = false
    @State private var message = ""
    @State private var removing: PersonalHostPeer?
    @State private var disconnect = false
    @State private var changed = false
    private var host: Bool { personalHost.config.hosting }
    private var upstream: PersonalHostPeer? { personalHost.config.upstream }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(String(localized: "个人主机")).font(.posPage)
                Spacer()
                Button(String(localized: "完成")) { personalHost.presenting = false }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
            }
            if !host && upstream == nil && personalHost.config.peers.isEmpty && personalHost.joining == nil {
                POSSegments(labels: [String(localized: "连接已有主机"), String(localized: "使用这台 Mac 托管")], selected: mode, width: 170) {
                    mode = $0
                    message = ""
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if let peer = upstream {
                        clientSettings(peer)
                    } else if host || mode == 1 || !personalHost.config.peers.isEmpty {
                        hostSettings
                    } else if let request = personalHost.joining {
                        joining(request)
                    } else {
                        connect
                    }
                    if personalHost.joining == nil {
                        Divider()
                        BundledNodeSettings(personalHost: personalHost, desktopSources: sources.union(upstream?.sources ?? []))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
            }
            if busy { ProgressView().controlSize(.small) }
            if !message.isEmpty || !personalHost.issue.isEmpty {
                Text(message.isEmpty ? personalHost.issue : message).font(.posControl).foregroundStyle(POS.posTextWarning)
            }
        }
        .padding(26).frame(width: 570, height: 596)
        .background(POS.posSurfacePaper).foregroundStyle(Color.ink).tint(Color.iris)
        .toggleStyle(.switch).controlSize(.small).disabled(busy)
        .onAppear { load() }
        .onChange(of: upstream?.id) { _, _ in load() }
        .onChange(of: background) { _, _ in changed = false }
        .onChange(of: phone) { _, _ in changed = false }
        .onDisappear { if personalHost.joining != nil { personalHost.cancelPairing() }; if copied { AgentClipboard.clear() } }
        .alert(String(localized: "停止连接这台主机？"), isPresented: $disconnect) {
            Button(String(localized: "停止连接"), role: .destructive) { perform { try personalHost.disconnect() } }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "本机将停止传输并丢弃这次配对的待发队列密钥。主机已保存的资料保留。若主机离线，请在主机另行移除设备。"))
        }
        .alert(String(localized: "移除这台设备？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { peer in
            Button(String(localized: "移除"), role: .destructive) { perform { try personalHost.revoke(peer.id) } }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { peer in Text(String(localized: "停止 \(peer.name) 的连接，保留已同步的资料。")) }
    }

    private func load() {
        bindAddress = personalHost.config.bindAddress
        addresses = PersonalHostNetwork.localAddresses()
        background = personalHost.config.background
        phone = personalHost.config.phoneAdmin
        mcp = upstream?.mcp ?? false
        sources = upstream?.sources ?? []
        clipScope = upstream?.clipScope
        sourceScopes = upstream?.sourceSelections?.mapValues(\.scope) ?? [:]
        address = upstream?.address ?? ""
        mode = host || !personalHost.config.peers.isEmpty ? 1 : 0
        message = ""
        changed = false
    }

    private func perform(_ body: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = ""
        personalHost.issue = ""
        Task {
            defer { busy = false }
            do { try await body() }
            catch { message = error.localizedDescription }
        }
    }

    private func note(_ value: String) -> some View {
        Text(value).font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func option(_ title: String, icon: String, flag: Binding<Bool>) -> some View {
        POSFormRow(title: title, icon: icon) {
            Toggle(title, isOn: flag).labelsHidden()
        }
    }

    @ViewBuilder private var addressField: some View {
        POSFormRow(title: String(localized: "主机地址"), icon: "network") {
            TextField(String(localized: "主机的 .local 名称、专网 IP 或 .ts.net 名称"), text: $address)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 265)
        }
        POSFormRow(title: "Tailscale", icon: "point.3.connected.trianglepath.dotted") {
            if let discovery, !discovery.peers.isEmpty {
                Menu {
                    ForEach(discovery.peers) { device in
                        let label = device.online ? device.name + " · " + device.address :
                            String(localized: "\(device.name) · \(device.address)（离线）")
                        Button(label) {
                            address = device.address
                            message = ""
                        }
                    }
                    Divider()
                    Button(String(localized: "刷新设备")) { findNetwork() }
                } label: {
                    Text(discovery.peers.first { $0.address == address }?.name ?? String(localized: "选择设备"))
                        .lineLimit(1)
                }.frame(width: 218, alignment: .trailing)
            } else {
                Button(String(localized: "查找专网设备")) { findNetwork() }.buttonStyle(POSChoice())
            }
        }
    }

    private func findNetwork() {
        perform {
            let network = try await PersonalHostNetwork.discover()
            discovery = network
            if network.peers.isEmpty { message = String(localized: "未找到其他设备，请检查它们是否已加入同一专网。") }
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "laptopcomputer.and.arrow.down").font(.system(size: 32)).foregroundStyle(Color.iris)
                .padding(.top, 18)
            Text(String(localized: "连接你的资料库")).font(.posTitle)
            note(String(localized: "让两台 Mac 接入同一局域网或专网。在存放资料的 Mac 上开启托管，再输入它的地址。"))
            POSFormGroup { addressField }
            Button(String(localized: "生成配对请求")) {
                perform { try personalHost.join(address: address.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }.buttonStyle(POSChoice(primary: true)).disabled(address.isEmpty)
            note(String(localized: "已有本机资料保持原样。连接后再选择要同步的来源和历史范围。"))
        }
    }

    @ViewBuilder private func joining(_ request: ComputerRequest) -> some View {
        VStack(spacing: 14) {
            Text(String(localized: "用已连接主机的 iPhone 扫码")).font(.posTitle)
            note(String(localized: "在「设备与设置」选择「批准新 Mac 接入」。主机需已解锁。"))
            if let filter = CIFilter(name: "CIQRCodeGenerator", parameters: [
                "inputMessage": Data(request.code.utf8), "inputCorrectionLevel": "M"]),
               let qr = filter.outputImage, let image = CIContext().createCGImage(qr, from: qr.extent) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 202, height: 202)
                    .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            Text(timerInterval: Date()...max(Date().addingTimeInterval(1), request.expires), countsDown: true)
                .monospacedDigit().font(.posMeta).frame(width: 56)
            note(String(localized: "也可在主机粘贴配对请求。两分钟内有效，仅交给自己的设备。"))
            HStack {
                Button(String(localized: "取消")) { personalHost.cancelPairing() }.buttonStyle(POSChoice())
                Button(copied ? String(localized: "已复制") : String(localized: "复制配对请求")) { copied = AgentClipboard.copy(request.code) }
                    .buttonStyle(POSChoice(primary: true))
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var hostSettings: some View {
        POSFormGroup {
            POSFormRow(title: personalHost.name, icon: "desktopcomputer") {
                Text(bindAddress ?? PersonalHostGateway.hostname).textSelection(.enabled).foregroundStyle(Color.hint)
            }
            POSFormRow(title: String(localized: "Mac 接入范围"), icon: "network") {
                Menu {
                    Button(String(localized: "所有接口")) { bindAddress = nil; changed = false }
                    ForEach(addresses) { local in
                        Button(local.title) { bindAddress = local.address; changed = false }
                    }
                    Divider()
                    Button(String(localized: "刷新本机地址")) { addresses = PersonalHostNetwork.localAddresses() }
                    Button(String(localized: "查找本机 Tailscale 地址")) {
                        perform {
                            let network = try await PersonalHostNetwork.discover()
                            addresses = PersonalHostNetwork.localAddresses()
                            bindAddress = try PersonalHostNetwork.requireLocal(network.address, on: addresses)
                            changed = false
                        }
                    }
                } label: {
                    Text(addresses.first { $0.address == bindAddress }?.title ?? bindAddress ?? String(localized: "所有接口"))
                }.frame(width: 230, alignment: .trailing)
            }
            option(String(localized: "允许已配对的 iPhone 批准新 Mac"), icon: "iphone", flag: $phone)
            option(String(localized: "桌面锁定后继续提供服务"), icon: "lock", flag: $background)
        }
        if bindAddress != nil {
            note(String(localized: "新配对和已配对 Mac 都只通过所选地址接入。局域网、ZeroTier 或 Tailscale 离线时不会改用其他接口。"))
        } else {
            note(String(localized: "所有接口均需配对。也可只选本机局域网、ZeroTier 或 Tailscale 的私网 IPv4 地址。"))
        }
        if background {
            note(String(localized: "系统锁屏时仍允许已授权的读写，并在本机整理记忆。手动锁定 PersonOS、退出、重启后首次解锁前及休眠时不可用。"))
        }
        HStack {
            if host {
                Button(String(localized: "停止托管")) { perform {
                    try personalHost.host(enabled: false, background: false, phone: false)
                    load()
                } }.buttonStyle(POSChoice())
            }
            Spacer()
            Button(host ? String(localized: "保存设置") : String(localized: "开启托管")) {
                perform {
                    try await personalHost.authenticate(String(localized: "允许已配对的 Mac 使用这台个人主机"))
                    try personalHost.host(enabled: true, background: background, phone: phone, bindAddress: bindAddress)
                    changed = true
                }
            }.buttonStyle(POSChoice(primary: true))
        }
        if changed { note(String(localized: "设置已保存。")) }
        if !personalHost.config.peers.isEmpty {
            Text(String(localized: "已配对的设备")).font(.posSection)
            POSFormGroup {
                ForEach(personalHost.config.peers) { device in
                    HStack(spacing: 12) {
                        Image(systemName: "laptopcomputer").foregroundStyle(Color.hint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name).font(.posControl)
                            Text(PersonalHostRight.allCases.filter(device.rights.contains).map(\.title).joined(separator: " · "))
                                .font(.posMeta).foregroundStyle(Color.muted)
                        }
                        Spacer()
                        if let date = personalHost.seen[device.id] { Text(date, style: .relative).font(.posMeta) }
                        else { Text(personalHost.active.contains(device.id) ? String(localized: "等待连接") : String(localized: "已暂停")).font(.posMeta) }
                        Button(String(localized: "移除")) { removing = device }.buttonStyle(POSChoice())
                    }.padding(.vertical, 10)
                    if host && device.rights.contains(.collect) {
                        option(String(localized: "接收 \(device.name) 的手动剪藏"), icon: "bookmark", flag: Binding(
                            get: { device.acceptsClips == true },
                            set: { enabled in
                                perform {
                                    if enabled {
                                        try await personalHost.authenticate(String(localized: "允许该设备发送手动剪藏和撤回未编辑的副本"))
                                    }
                                    try personalHost.allowClips(from: device.id, enabled: enabled)
                                }
                            }))
                    }
                    if host {
                        PersonalHostSourceGrants(device: device) { grants in
                            perform {
                                if !grants.isSubset(of: device.acceptedSources ?? []) {
                                    try await personalHost.authenticate(String(localized: "允许这台 Mac 同步所选来源"))
                                }
                                try personalHost.acceptSources(grants, from: device)
                            }
                        }
                    }
                }
            }
            if host && personalHost.config.peers.contains(where: { $0.rights.contains(.collect) }) {
                note(String(localized: "接收含附件的剪藏，允许原设备撤回未编辑的副本。双方都需开启浏览器剪藏。关闭接收会保留已有副本。"))
            }
        }
        if host {
            Text(String(localized: "添加 Mac")).font(.posSection)
            if let pending = personalHost.pairingName {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "等待 \(pending) 连接")).font(.posControl)
                    Spacer()
                    Button(String(localized: "取消")) { personalHost.cancelPairing() }.buttonStyle(POSChoice())
                }
            } else {
                POSFormGroup {
                    SecureField(String(localized: "粘贴新 Mac 上的配对请求"), text: $code).textFieldStyle(.plain).frame(height: 46)
                    if let request = try? ComputerRequest.parse(code) {
                        POSFormRow(title: request.name, icon: "laptopcomputer") { Text(String(localized: "待批准")) }
                        ForEach(PersonalHostRight.allCases, id: \.self) { right in
                            option(right.title, icon: right == .browse ? "book" : "arrow.up.doc",
                                   flag: Binding(get: { permissions.contains(right) }, set: { on in
                                if on { permissions.insert(right) } else { permissions.remove(right) }
                            }))
                        }
                    }
                }
                if !code.isEmpty {
                    if (try? ComputerRequest.parse(code)) == nil { note(String(localized: "配对请求无效或已过期。")) }
                    else {
                        Button(String(localized: "允许接入")) {
                            perform {
                                try await personalHost.authenticate(String(localized: "批准这台 Mac 按勾选的范围接入"))
                                try await personalHost.approve(code: code, rights: permissions)
                                code = ""
                                permissions = [.browse]
                            }
                        }.buttonStyle(POSChoice(primary: true)).disabled(permissions.isEmpty)
                    }
                }
            }
        }
    }

    @ViewBuilder private func clientSettings(_ peer: PersonalHostPeer) -> some View {
        PersonalHostConnection(client: personalHost.client, name: peer.name)
        POSFormGroup {
            addressField
            if peer.rights.contains(.browse) {
                option(String(localized: "本机 AI 向这台主机申请摘录"), icon: "doc.text", flag: $mcp)
            }
        }
        PersonalHostSourceSettings(client: personalHost.client, scopes: $sourceScopes)
        if peer.rights.contains(.collect) {
            Text(String(localized: "同步到 \(peer.name)")).font(.posSection)
            POSFormGroup {
                ForEach(LocalAgent.allCases) { agent in
                    option(agent.name, icon: "terminal", flag: Binding(get: { sources.contains(agent) }, set: { enabled in
                        if enabled { sources.insert(agent) } else { sources.remove(agent) }
                    }))
                }
            }
            POSFormGroup { AgentIntervalRow(sync: sync) }
            note(String(localized: "所选来源的历史和新会话将发送到主机，原日志保留在本机。其他来源仍按本机设置处理。"))
            PersonalHostClipSettings(personalHost: personalHost, peer: peer, scope: $clipScope)
        }
        HStack {
            Button(String(localized: "停止连接")) { disconnect = true }.buttonStyle(POSChoice())
            Spacer()
            Button(String(localized: "应用并完成")) {
                perform {
                    var updated = peer
                    updated.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.sources = sources
                    updated.mcp = mcp
                    let scopeChanged = sourceScopes != (peer.sourceSelections?.mapValues(\.scope) ?? [:])
                    if updated.mcp != peer.mcp || updated.sources != peer.sources || scopeChanged || (clipScope != nil && clipScope != peer.clipScope) {
                        try await personalHost.authenticate(String(localized: "更新本机向个人主机开放的权限"))
                    }
                    if clipScope != peer.clipScope {
                        updated = try await PersonalHostClipSync.preparing(clipScope, for: updated)
                    }
                    if scopeChanged {
                        updated.sourceSelections = try await personalHost.local.sourceSelections(
                            sourceScopes, keeping: peer.sourceSelections ?? [:])
                    }
                    try personalHost.configure(updated)
                    await sync.connect(sources, installPlugins: false)
                    personalHost.presenting = false
                    open()
                }
            }.buttonStyle(POSChoice(primary: true))
        }
    }
}

private struct PersonalHostConnection: View {
    @ObservedObject var client: PersonalHostClient
    let name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(name, systemImage: "desktopcomputer").font(.posSection)
                Text(client.connected ? String(localized: "已连接") : String(localized: "等待主机")).foregroundStyle(Color.hint)
                Spacer()
                if client.pending > 0 { Text(String(localized: "\(client.pending.formatted()) 份会话待同步")).font(.posControl) }
                Button(String(localized: "立即同步")) { client.flush() }.buttonStyle(POSChoice())
            }
            if let date = client.lastContact {
                let stamp = date.formatted(date: .abbreviated, time: .shortened)
                Text(String(localized: "上次连接 \(stamp)")).font(.posMeta).foregroundStyle(Color.hint)
            }
            if !client.issue.isEmpty { Text(client.issue).font(.posControl).foregroundStyle(POS.posTextWarning) }
        }
    }
}
