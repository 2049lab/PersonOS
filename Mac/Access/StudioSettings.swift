import CoreImage
import SwiftUI

struct StudioRow: View {
    @ObservedObject var studio: StudioGateway
    var body: some View {
        POSFormGroup {
            POSNavigationRow(title: "个人主机", icon: "desktopcomputer",
                             value: studio.config.upstream?.name ?? (studio.config.hosting ? "这台 Mac" : "未连接")) {
                studio.presenting = true
            }
        }
    }
}

struct StudioSettings: View {
    @ObservedObject var studio: StudioGateway
    @ObservedObject var pa: PASettings
    @ObservedObject var sync: AgentSync
    let open: () -> Void
    @State private var mode = 0
    @State private var address = ""
    @State private var discovery: StudioNetwork?
    @State private var bindAddress: String?
    @State private var background = false
    @State private var phone = false
    @State private var route: String?
    @State private var permissions = Set<StudioRight>([.browse])
    @State private var code = ""
    @State private var copied = false
    @State private var mcp = false
    @State private var sources = Set<LocalAgent>()
    @State private var busy = false
    @State private var message = ""
    @State private var removing: StudioPeer?
    @State private var disconnect = false
    @State private var changed = false
    private var host: Bool { studio.config.hosting }
    private var upstream: StudioPeer? { studio.config.upstream }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("个人主机").font(.posPage)
                Spacer()
                Button("完成") { studio.presenting = false }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
            }
            if !host && upstream == nil && studio.config.peers.isEmpty && studio.joining == nil {
                POSSegments(labels: ["连接已有主机", "使用这台 Mac 托管"], selected: mode, width: 170) {
                    mode = $0
                    message = ""
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if let peer = upstream {
                        clientSettings(peer)
                    } else if host || mode == 1 || !studio.config.peers.isEmpty {
                        hostSettings
                    } else if let request = studio.joining {
                        joining(request)
                    } else {
                        connect
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
            }
            if busy { ProgressView().controlSize(.small) }
            if !message.isEmpty || !studio.issue.isEmpty {
                Text(message.isEmpty ? studio.issue : message).font(.posControl).foregroundStyle(POS.posTextWarning)
            }
        }
        .padding(26).frame(width: 570, height: 596)
        .background(POS.posSurfacePaper).foregroundStyle(Color.ink).tint(Color.iris)
        .toggleStyle(.switch).controlSize(.small).disabled(busy)
        .onAppear { load() }
        .onChange(of: upstream?.id) { _, _ in load() }
        .onChange(of: background) { _, _ in changed = false }
        .onChange(of: phone) { _, _ in changed = false }
        .onChange(of: route) { _, _ in changed = false }
        .onDisappear { if studio.joining != nil { studio.cancelPairing() }; if copied { AgentClipboard.clear() } }
        .alert("停止连接这台主机？", isPresented: $disconnect) {
            Button("停止连接", role: .destructive) { perform { try studio.disconnect() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本机将停止传输并丢弃这次配对的待发队列密钥。主机已保存的资料保留。若主机离线，请在主机另行移除设备。")
        }
        .alert("移除这台设备？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { peer in
            Button("移除", role: .destructive) { perform { try studio.revoke(peer.id) } }
            Button("取消", role: .cancel) {}
        } message: { peer in Text("停止 \(peer.name) 的连接，保留已同步的资料。") }
    }

    private func load() {
        bindAddress = studio.config.bindAddress
        background = studio.config.background
        phone = studio.config.phoneAdmin
        route = upstream == nil ? studio.config.localRoute : upstream?.offer
        mcp = upstream?.mcp ?? false
        sources = upstream?.sources ?? []
        address = upstream?.address ?? ""
        mode = host || !studio.config.peers.isEmpty ? 1 : 0
        message = ""
        changed = false
    }

    private func perform(_ body: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = ""
        studio.issue = ""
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
        POSFormRow(title: "主机地址", icon: "network") {
            TextField("Studio.local、专网 IP 或 .ts.net", text: $address)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 265)
        }
        POSFormRow(title: "Tailscale", icon: "point.3.connected.trianglepath.dotted") {
            if let discovery, !discovery.peers.isEmpty {
                Menu {
                    ForEach(discovery.peers) { device in
                        Button(device.name + " · " + device.address + (device.online ? "" : "（离线）")) {
                            address = device.address
                            message = ""
                        }
                    }
                    Divider()
                    Button("刷新设备") { findNetwork() }
                } label: {
                    Text(discovery.peers.first { $0.address == address }?.name ?? "选择设备")
                        .lineLimit(1)
                }.frame(width: 218, alignment: .trailing)
            } else {
                Button("查找专网设备") { findNetwork() }.buttonStyle(POSChoice())
            }
        }
    }

    private func findNetwork() {
        perform {
            let network = try await StudioNetwork.discover()
            discovery = network
            if network.peers.isEmpty { message = "未找到其他设备，请检查它们是否已加入同一专网。" }
        }
    }

    private var modelPicker: some View {
        POSFormRow(title: "提供模型", icon: "cpu") {
            Menu {
                Button("关闭") { route = nil }
                ForEach(pa.models) { model in
                    Button(model.name + " · " + model.providerName) { route = model.historyID }
                }
            } label: {
                Text(route.flatMap { key in pa.models.first { $0.historyID == key }?.name } ?? (route == nil ? "关闭" : "模型已移除"))
                    .lineLimit(1)
            }.frame(maxWidth: 235, alignment: .trailing)
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: "laptopcomputer.and.arrow.down").font(.system(size: 32)).foregroundStyle(Color.iris)
                .padding(.top, 18)
            Text("连接你的资料库").font(.posTitle)
            note("让两台 Mac 接入同一局域网或专网。在存放资料的 Mac 上开启托管，再输入它的地址。")
            POSFormGroup { addressField }
            Button("生成配对请求") {
                perform { try studio.join(address: address.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }.buttonStyle(POSChoice(primary: true)).disabled(address.isEmpty)
            note("已有本机资料保持原样。连接后再选择要同步的会话来源。")
        }
    }

    @ViewBuilder private func joining(_ request: ComputerRequest) -> some View {
        VStack(spacing: 14) {
            Text("用已连接主机的 iPhone 扫码").font(.posTitle)
            note("在「设备与设置」选择「批准新 Mac 接入」。主机需已解锁。")
            if let filter = CIFilter(name: "CIQRCodeGenerator", parameters: [
                "inputMessage": Data(request.code.utf8), "inputCorrectionLevel": "M"]),
               let qr = filter.outputImage, let image = CIContext().createCGImage(qr, from: qr.extent) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable().frame(width: 202, height: 202)
                    .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            Text(timerInterval: Date()...max(Date().addingTimeInterval(1), request.expires), countsDown: true)
                .monospacedDigit().font(.posMeta).frame(width: 56)
            note("也可在主机粘贴配对请求。两分钟内有效，仅交给自己的设备。")
            HStack {
                Button("取消") { studio.cancelPairing() }.buttonStyle(POSChoice())
                Button(copied ? "已复制" : "复制配对请求") { copied = AgentClipboard.copy(request.code) }
                    .buttonStyle(POSChoice(primary: true))
            }
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var hostSettings: some View {
        POSFormGroup {
            POSFormRow(title: studio.name, icon: "desktopcomputer") {
                Text(bindAddress ?? StudioGateway.hostname).textSelection(.enabled).foregroundStyle(Color.hint)
            }
            POSFormRow(title: "Mac 接入范围", icon: "network") {
                Menu {
                    Button("所有接口") { bindAddress = nil; changed = false }
                    Button("仅 Tailscale") {
                        perform {
                            bindAddress = try await StudioNetwork.discover().address
                            changed = false
                        }
                    }
                } label: { Text(bindAddress == nil ? "所有接口" : "仅 Tailscale") }.frame(width: 174, alignment: .trailing)
            }
            option("允许已配对的 iPhone 批准新 Mac", icon: "iphone", flag: $phone)
            option("桌面锁定后继续提供服务", icon: "lock", flag: $background)
            modelPicker
        }
        if bindAddress != nil {
            note("新配对和已配对 Mac 都只通过上方 Tailscale 地址接入。专网不可用时不会改用其他接口。")
        } else {
            note("所有接口均需配对。跨网络建议选择「仅 Tailscale」。")
        }
        if background {
            note("系统锁屏时仍允许已授权的读写和提问，并在本机整理记忆。手动锁定 PersonOS、退出、重启后首次解锁前及休眠时不可用。")
        }
        if route != nil { note("获准浏览的设备可把问题与所选摘录发送给该模型。仅选择允许处理这些资料的服务。") }
        HStack {
            if host {
                Button("停止托管") { perform {
                    try studio.host(enabled: false, background: false, phone: false, route: nil)
                    load()
                } }.buttonStyle(POSChoice())
            }
            Spacer()
            Button(host ? "保存设置" : "开启托管") {
                perform {
                    try await studio.authenticate("允许已配对的 Mac 使用这台个人主机")
                    try studio.host(enabled: true, background: background, phone: phone, route: route, bindAddress: bindAddress)
                    changed = true
                }
            }.buttonStyle(POSChoice(primary: true))
        }
        if changed { note("设置已保存。") }
        if !studio.config.peers.isEmpty {
            Text("已配对的设备").font(.posSection)
            POSFormGroup {
                ForEach(studio.config.peers) { device in
                    HStack(spacing: 12) {
                        Image(systemName: "laptopcomputer").foregroundStyle(Color.hint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(device.name).font(.posControl)
                            Text(StudioRight.allCases.filter(device.rights.contains).map(\.title).joined(separator: " · "))
                                .font(.posMeta).foregroundStyle(Color.muted)
                        }
                        Spacer()
                        if let date = studio.seen[device.id] { Text(date, style: .relative).font(.posMeta) }
                        else { Text(studio.active.contains(device.id) ? "等待连接" : "已暂停").font(.posMeta) }
                        Button("移除") { removing = device }.buttonStyle(POSChoice())
                    }.padding(.vertical, 10)
                }
            }
        }
        if host {
            Text("添加 Mac").font(.posSection)
            if let pending = studio.pairingName {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("等待 \(pending) 连接").font(.posControl)
                    Spacer()
                    Button("取消") { studio.cancelPairing() }.buttonStyle(POSChoice())
                }
            } else {
                POSFormGroup {
                    SecureField("粘贴新 Mac 上的配对请求", text: $code).textFieldStyle(.plain).frame(height: 46)
                    if let request = try? ComputerRequest.parse(code) {
                        POSFormRow(title: request.name, icon: "laptopcomputer") { Text("待批准") }
                        ForEach(StudioRight.allCases, id: \.self) { right in
                            option(right.title, icon: right == .provider ? "cpu" : right == .browse ? "book" : "arrow.up.doc",
                                   flag: Binding(get: { permissions.contains(right) }, set: { on in
                                if on { permissions.insert(right) } else { permissions.remove(right) }
                            }))
                        }
                    }
                }
                if !code.isEmpty {
                    if (try? ComputerRequest.parse(code)) == nil { note("配对请求无效或已过期。") }
                    else {
                        Button("允许接入") {
                            perform {
                                try await studio.authenticate("批准这台 Mac 按勾选的范围接入")
                                try await studio.approve(code: code, rights: permissions)
                                code = ""
                                permissions = [.browse]
                            }
                        }.buttonStyle(POSChoice(primary: true)).disabled(permissions.isEmpty)
                    }
                }
            }
        }
    }

    @ViewBuilder private func clientSettings(_ peer: StudioPeer) -> some View {
        StudioConnection(client: studio.client, name: peer.name)
        POSFormGroup {
            addressField
            if peer.rights.contains(.browse) {
                option("本机 AI 向这台主机申请摘录", icon: "doc.text", flag: $mcp)
            }
            if peer.rights.contains(.provider) { modelPicker }
        }
        if peer.rights.contains(.provider) {
            note("启用后，主机可向此模型发送问题与勾选的摘录。使用本机「模型与回复」中的配置，凭据不会发送给主机。")
        }
        if peer.rights.contains(.collect) {
            Text("同步到 \(peer.name)").font(.posSection)
            POSFormGroup {
                ForEach(LocalAgent.allCases) { agent in
                    option(agent.name, icon: "terminal", flag: Binding(get: { sources.contains(agent) }, set: { enabled in
                        if enabled { sources.insert(agent) } else { sources.remove(agent) }
                    }))
                }
            }
            POSFormGroup { AgentIntervalRow(sync: sync) }
            note("所选来源的历史和新会话将发送到主机，原日志保留在本机。其他来源仍按本机设置处理。")
        }
        HStack {
            Button("停止连接") { disconnect = true }.buttonStyle(POSChoice())
            Spacer()
            Button("应用并完成") {
                perform {
                    var updated = peer
                    updated.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.sources = sources
                    updated.mcp = mcp
                    updated.offer = route
                    if updated.offer != peer.offer || updated.mcp != peer.mcp || updated.sources != peer.sources {
                        try await studio.authenticate("更新本机向个人主机开放的权限")
                    }
                    try studio.configure(updated)
                    await sync.connect(sources, installPlugins: false)
                    studio.presenting = false
                    open()
                }
            }.buttonStyle(POSChoice(primary: true))
        }
    }
}

private struct StudioConnection: View {
    @ObservedObject var client: StudioClient
    let name: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(name, systemImage: "desktopcomputer").font(.posSection)
                Text(client.connected ? "已连接" : "等待主机").foregroundStyle(Color.hint)
                Spacer()
                Text("\(client.pending) 份待同步").font(.posControl)
                Button("立即同步") { client.flush() }.buttonStyle(POSChoice())
            }
            if let date = client.lastContact {
                Text("上次连接 " + date.formatted(date: .abbreviated, time: .shortened)).font(.posMeta).foregroundStyle(Color.hint)
            }
            if !client.issue.isEmpty { Text(client.issue).font(.posControl).foregroundStyle(POS.posTextWarning) }
            if !client.modelIssue.isEmpty { Text(client.modelIssue).font(.posControl).foregroundStyle(POS.posTextWarning) }
        }
    }
}
