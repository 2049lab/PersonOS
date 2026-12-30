import AppKit
import SwiftUI

protocol WeChatVault {
    func read() throws -> Data?
    func replace(_ data: Data) throws
    func remove() throws
}

extension PAKeychain: WeChatVault {}

struct WeChatSettings: Codable, Sendable {
    static let defaultPort = 17870
    static let ports = 1024...65535
    let port: Int
    let token: String

    var validCredential: Bool {
        token.utf8.count == 47 && token.range(of: "^wfi_[a-zA-Z0-9_-]{43}$", options: .regularExpression) != nil
    }
}

struct WeChatDetail: View {
    let m: PersonModel
    @ObservedObject var link: LibraryConnector
    @State private var managing = false
    @State private var reading = false
    @State private var confirm = false
    @State private var mode: Int?

    var body: some View {
        let selected = mode ?? (WeChatImport.available && !link.connected ? 0 : 1)
        POSSegments(labels: [String(localized: "本机导入"), String(localized: "自动同步")], selected: selected, width: 102) { mode = $0 }
        if selected == 0 {
            WeChatImportPanel(m: m, link: link)
        } else {
            subscription
        }
    }

    @ViewBuilder private var subscription: some View {
        if link.connected {
            if link.needsReconnect {
                Text(String(localized: "采集器或账号已变化。同步已暂停，请先断开，再重新连接。"))
                    .font(.posControl).foregroundStyle(Color.hint)
            } else if link.paused && link.report.lastSuccess == nil {
                Text(link.report.chats == 0
                    ? String(localized: "还没有获准的会话。请在 WeFlow 核对账号和授权范围，再到「会话管理」刷新。")
                    : String(localized: "已连接，尚未读取正文。先选择类别，或在「会话管理」里排除个别会话，再点「开启同步」。"))
                    .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            }
            POSFormGroup {
                POSFormRow(title: String(localized: "已连接"), icon: "link") {
                    Text("127.0.0.1:\(link.report.port.map(String.init) ?? "")").foregroundStyle(Color.hint)
                    Button(String(localized: "断开连接")) { confirm = true }.buttonStyle(POSChoice())
                        .alert(String(localized: "断开微信连接？"), isPresented: $confirm) {
                            Button(String(localized: "取消"), role: .cancel) {}
                            Button(String(localized: "断开连接"), role: .destructive) { link.disconnect() }
                        } message: { Text(String(localized: "删除本机应用凭据，保留已同步的原文、进度和偏好。可用新凭据重新连接。")) }
                }
                if !link.needsReconnect {
                    POSFormRow(title: String(localized: "自动同步"), icon: "arrow.triangle.2.circlepath") {
                        if link.running { ProgressView().controlSize(.small) }
                        Button(link.paused ? (link.report.lastSuccess == nil ? String(localized: "开启同步") : String(localized: "继续同步")) : String(localized: "暂停同步")) {
                            link.pauseWeChat(!link.paused)
                        }.buttonStyle(POSChoice(primary: link.paused)).disabled(link.paused && link.running)
                    }
                }
                if !link.paused {
                    ConnectorSyncRows(frequency: SyncCadence.standard.label(.wechat),
                                      lastSuccess: link.report.lastSuccess, running: link.running,
                                      queued: link.refreshRequested, disabled: link.manual) {
                        link.schedule(refresh: true)
                    }
                }
                POSNavigationRow(title: String(localized: "查看消息"), icon: "text.bubble") { reading = true }
            }
            .sheet(isPresented: $reading) {
                WeChatMessages(link: link).preferredColorScheme(.light)
            }
            if !link.needsReconnect {
                ChatScopeControls(connector: link, managing: $managing)
                    .sheet(isPresented: $managing) {
                        SourceDirectoryView(connector: link).preferredColorScheme(.light)
                    }
            }
        } else if link.source.worker == nil {
            Text(String(localized: "请在插件市场重新安装 WeFlow 采集器。本机导入仍可使用。"))
                .font(.posControl).foregroundStyle(Color.hint)
        } else {
            WeFlowSetup(link: link).id(link.source.worker)
        }
        if !link.issue.isEmpty {
            Text(link.issue).font(.posControl).foregroundStyle(POS.posTextWarning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

private struct WeFlowSetup: View {
    @ObservedObject var link: LibraryConnector
    @State private var port = String(WeChatSettings.defaultPort)
    @State private var token = ""
    @State private var application: URL?
    @State private var request: UUID?
    @State private var checking = false
    @State private var result: LibraryConnector.Report?

    private var endpoint: Int? {
        guard let value = Int(port), WeChatSettings.ports.contains(value) else { return nil }
        return value
    }
    private var ready: Bool { result?.available == true }
    private var autoProbe: Bool { !HubStore.hasWorker(link.source.packageID) }
    private var credential: String { token.trimmingCharacters(in: .whitespacesAndNewlines) }
    private let releases = URL(string: "https://github.com/hicccc77/WeFlow/releases")!

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            preparation
            Rule()
            service
            Rule()
            authorization
        }
        .font(.posControl)
        .disabled(link.running)
        .task(id: request) {
            guard !link.running else { return }
            application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.weflow.lite")
                .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            // Showing setup must not execute a newly installed external worker.
            guard autoProbe || request != nil else { return }
            guard let number = endpoint else { checking = false; return }
            checking = true
            let response = await link.checkWeFlow(port: number)
            guard !Task.isCancelled, number == endpoint else { return }
            result = response
            checking = false
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if autoProbe && !link.running && !checking { request = UUID() }
        }
    }

    private var preparation: some View {
        step(1, ready || application != nil ? String(localized: "已找到 WeFlow Lite") : String(localized: "安装 WeFlow Lite"),
             complete: ready || application != nil) {
            if let application, !ready {
                Button(String(localized: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([application]) }
                    .buttonStyle(POSChoice())
            } else if !ready {
                Link(destination: releases) {
                    HStack(spacing: POS.posSpace4) {
                        Text(String(localized: "查看发布页"))
                        Image(systemName: "arrow.up.right").font(.posMeta)
                    }
                }.buttonStyle(POSChoice(primary: true))
            }
        } detail: {
            if !ready && application == nil {
                hint(String(localized: "选择 macOS arm64 版本，解压后移入「应用程序」。若 macOS 无法验证，请等待可通过验证的版本。"))
            }
            hint(String(localized: "打开 WeFlow，选中微信账号，确认能看到要同步的会话。"))
        }
    }

    private var service: some View {
        step(2, ready ? String(localized: "已检测到本机端口") : String(localized: "开启本机服务"), complete: ready) {
            HStack(spacing: POS.posSpace8) {
                Text(String(localized: "端口")).foregroundStyle(Color.hint)
                TextField("17870", text: $port).frame(width: 68).multilineTextAlignment(.center)
                    .accessibilityLabel(String(localized: "本机端口"))
                    .onChange(of: port) {
                        result = nil
                        checking = false
                        token = ""
                    }
                Button(checking ? String(localized: "检测中…") : result == nil ? String(localized: "检测") : String(localized: "重新检测")) { request = UUID() }
                    .buttonStyle(POSChoice()).disabled(checking || endpoint == nil)
            }
        } detail: {
            if endpoint == nil {
                hint(String(localized: "请输入 1024 到 65535 之间的端口。"), warning: true)
            } else if ready {
                hint(String(localized: "端口可访问。连接时会验证凭据和读取权限。若 WeFlow 暂时无法创建授权，可切换到「本机导入」。"))
            } else {
                hint(autoProbe
                     ? String(localized: "在 WeFlow「数据集成中心」点「开启服务」。返回此页会自动检测。")
                     : String(localized: "在 WeFlow「数据集成中心」点「开启服务」。返回此页后点「检测」。"))
                if let issue = result?.issue, !checking {
                    hint(issue, warning: application != nil || port != String(WeChatSettings.defaultPort))
                }
            }
        }
    }

    private var authorization: some View {
        step(3, String(localized: "授权 PersonOS")) { EmptyView() } detail: {
            hint(String(localized: "在「数据集成中心」点「添加应用」，名称填 PersonOS。保留默认的「授权账号信息」「会话列表」「消息分页」。"))
            hint(String(localized: "要同步全部历史和新会话，选所有会话，起止时间留空。选好有效期，点「创建授权」→「复制凭据」。凭据只显示一次。"))
            HStack(spacing: POS.posSpace12) {
                SecureField(String(localized: "粘贴应用凭据"), text: $token).accessibilityLabel(String(localized: "应用凭据"))
                    .onSubmit { connect() }
                Button(link.running ? String(localized: "连接中…") : String(localized: "连接")) { connect() }
                    .buttonStyle(POSChoice(primary: ready)).disabled(!ready || checking || credential.isEmpty)
            }.padding(.top, POS.posSpace4)
            hint(String(localized: "凭据存入本机钥匙串。连接时只读取目录，选好范围再开启同步。"))
        }
    }

    private func step<Accessory: View, Detail: View>(
        _ number: Int, _ title: String, complete: Bool = false,
        @ViewBuilder accessory: () -> Accessory, @ViewBuilder detail: () -> Detail
    ) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack(spacing: POS.posSpace8) {
                Image(systemName: complete ? "checkmark.circle.fill" : "\(number).circle")
                    .font(.posSection).frame(width: POS.posSpace20)
                    .foregroundStyle(complete ? POS.posTextSuccess : Color.hint).accessibilityHidden(true)
                Text(title).font(.posTitle)
                Spacer(minLength: POS.posSpace4)
                accessory()
            }
            VStack(alignment: .leading, spacing: POS.posSpace4) { detail() }
                .padding(.leading, POS.posSpace28)
        }
    }

    private func hint(_ text: String, warning: Bool = false) -> some View {
        Text(text).foregroundStyle(warning ? POS.posTextWarning : Color.hint)
            .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
    }

    private func connect() {
        guard ready, !checking, !link.running, let number = endpoint, !credential.isEmpty else { return }
        let config = WeChatSettings(port: number, token: credential)
        Task { await link.linkWeChat(config) }
    }
}

/// Query only the local mirror. Search never expands the scope of a connection.
struct WeChatMessage: Identifiable, Sendable {
    let chat, title, mid, sender, body: String
    let sent: Int64
    var id: String { "\(chat.utf8.count):\(chat)\(mid)" }

    static func page(_ query: String, chat: SourceDirectory.Entry?, before: Self?, imported: Bool = false) throws -> [Self] {
        if imported {
            guard chat == nil else { throw LocalFailure(String(localized: "请重新打开本机导入记录。")) }
            return try read(SQL(WeChatImport.database, readOnly: true), query, chat: nil, before: before, imported: true)
        }
        let directory = SourceDirectory(source: .wechat)
        let pin = try directory.account()
        guard chat == nil || chat?.account == pin else { throw LocalFailure(String(localized: "请重新打开会话。")) }
        let db = try SQL(directory.database(pin), readOnly: true)
        let page = try read(db, query, chat: chat, before: before, imported: false)
        guard try directory.account() == pin else { throw LocalFailure(String(localized: "请重新打开会话。")) }
        return page
    }

    static func read(_ db: SQL, _ query: String, chat: SourceDirectory.Entry?, before: Self?,
                     imported: Bool, limit: Int = 51) throws -> [Self] {
        var sql = "1"
        var args = [String]()
        if !query.isEmpty {
            let words = OriginalText.components(query)
            args = words.isEmpty ? [query] : words
            sql = OriginalText(words: args).predicate(in: ["m.body", "m.sender", "c.title"])
        }
        if let chat { sql += " AND m.chat=?"; args.append(chat.id) }
        if let before {
            sql += " AND (m.sent,m.chat,m.mid)<(CAST(? AS INTEGER),?,?)"
            args += [String(before.sent), before.chat, before.mid]
        }
        sql += " ORDER BY m.sent DESC,m.chat DESC,m.mid DESC LIMIT \(limit)"
        return try select(db, imported: imported, where: sql, args)
    }

    static func select(_ db: SQL, imported: Bool, where condition: String, _ args: [String]) throws -> [Self] {
        let relation = imported ? "chats" : "eligible"
        let rows = try db.cancellableRead("""
            SELECT m.chat,c.title,m.mid,m.sent,m.sender,m.body
            FROM messages m JOIN \(relation) c ON m.chat=c.id WHERE \(condition)
            """, args)
        return rows.map { Self(chat: $0["chat"], title: $0["title"], mid: $0["mid"],
                               sender: $0["sender"], body: $0["body"], sent: Int64($0["sent"]) ?? 0) }
    }
}

struct WeChatMessages: View {
    @ObservedObject var link: LibraryConnector
    var chat: SourceDirectory.Entry?
    var imported = false
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var rows = [WeChatMessage]()
    @State private var more = false
    @State private var busy = false
    @State private var issue = ""
    @State private var request = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(imported ? String(localized: "微信消息 · 本机导入") : chat?.title ?? String(localized: "微信消息")).font(.posPage).lineLimit(1)
                Spacer()
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新本机记录")) { request = UUID() }
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
                TextField(String(localized: "搜索会话、发送人或正文"), text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) { query = "" }
                }
            }.padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            if rows.isEmpty {
                VStack {
                    if busy { ProgressView().controlSize(.small) }
                    else if issue.isEmpty {
                        let empty = imported ? String(localized: "暂无导入消息") : (link.paused ? String(localized: "开启同步后可在这里查看原文") : String(localized: "暂无已同步的消息"))
                        Text(query.isEmpty ? empty : String(localized: "没有匹配的消息"))
                            .foregroundStyle(Color.hint)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: POS.posSpace12) {
                        ForEach(rows) { row in
                            HStack {
                                Text(row.sender).font(.posTitle).lineLimit(1)
                                if chat == nil { Text(row.title).foregroundStyle(Color.hint).lineLimit(1) }
                                Spacer()
                                Text(Date(timeIntervalSince1970: Double(row.sent) / 1000),
                                     format: .dateTime.year().month().day().hour().minute().second())
                                    .font(.posMeta).foregroundStyle(Color.muted)
                            }
                            WeChatMessageText(row: row, term: query.trimmingCharacters(in: .whitespacesAndNewlines))
                            Rule()
                        }
                        if more {
                            Button(String(localized: "查看更早的消息")) { Task { await load(append: true) } }
                                .buttonStyle(POSChoice()).disabled(busy)
                        }
                    }.padding(.trailing, POS.posSpace8)
                }.id(request)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 620, height: 560)
        .background(Color.white).foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .onChange(of: query) { rows = []; request = UUID() }
        .onChange(of: link.report.updated) { if !imported { request = UUID() } }
        .onChange(of: link.connected) { if !imported { rows = []; request = UUID() } }
        .task(id: request) { await load(append: false) }
    }

    private func load(append: Bool) async {
        let identity = request, term = query.trimmingCharacters(in: .whitespacesAndNewlines), scope = chat
        let cursor = append ? rows.last : nil, local = imported
        busy = true
        issue = ""
        defer { if identity == request { busy = false } }
        do {
            if !term.isEmpty && !append { try await Task.sleep(for: .milliseconds(220)) }
            let result = try await Task.detached(priority: .utility) {
                try WeChatMessage.page(term, chat: scope, before: cursor, imported: local)
            }.value
            guard identity == request && !Task.isCancelled else { return }
            if !append { rows.removeAll() }
            rows.append(contentsOf: result.prefix(50))
            more = result.count > 50
        } catch {
            if identity == request && !Task.isCancelled { rows = []; issue = String(localized: "未能读取本机微信记录。") }
        }
    }
}

private struct WeChatImportPanel: View {
    let m: PersonModel
    @State private var importing = false
    @ObservedObject var link: LibraryConnector
    @State private var summary: WeChatImport.Summary?
    @State private var reading = false
    @State private var issue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            POSFormGroup {
                POSFormRow(title: "WeFlow JSON", icon: "folder") {
                    Button(summary == nil ? String(localized: "选择导出文件夹") : String(localized: "继续导入")) { importing = true }
                        .buttonStyle(POSChoice(primary: summary == nil))
                }
                if let summary {
                    POSNavigationRow(title: String(localized: "查看消息"), icon: "text.bubble",
                                     value: String(localized: "\(summary.chats.formatted()) 个会话 · \(summary.messages.formatted()) 条")) { reading = true }
                }
            }
            if let first = summary?.first, let last = summary?.last {
                let startDate = first.formatted(date: .numeric, time: .omitted)
                let endDate = last.formatted(date: .numeric, time: .omitted)
                Text(String(localized: "\(startDate) – \(endDate) · 仅本机，新增消息需再次导入。"))
            } else {
                Text(String(localized: "在 WeFlow 选择私聊和群聊，导出「JSON 数据」，然后选择本次导出的文件夹。无需应用凭据。"))
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
        }
        .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $reading) {
            WeChatMessages(link: link, imported: true).preferredColorScheme(.light)
        }
        .sheet(isPresented: $importing) {
            ImportCenter(m: m, initial: .wechat).preferredColorScheme(.light)
        }
        .task(id: importing) {
            guard !importing else { return }
            do { summary = try await Task.detached(priority: .utility) { try WeChatImport.summary() }.value }
            catch { issue = String(localized: "未能打开本机导入记录。") }
        }
    }

}
