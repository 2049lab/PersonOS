import AppKit
import SwiftUI

extension OnePasswordIndex {
    static var connectedKey: String { "onepassword.linked." + Library.hash(Library.support.path) }
}

/// Explicit, foreground-only collection. Nothing here goes through the archive,
/// the shared search index, or the periodic connector scheduler.
@MainActor struct OnePasswordPanel: View {
    private enum Step { case saved, accounts, vaults, logins, review }
    private enum Recovery { case installApp, installCLI, settings, retry }
    private typealias Entry = OnePasswordIndex.Entry
    private static let index = OnePasswordIndex(bundle: Bundle.main.bundleIdentifier ?? "com.personos.local",
                                                library: Library.support)

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var lock: AppLock
    @AppStorage(OnePasswordIndex.connectedKey) private var connected = false
    @State private var step: Step = .saved
    @State private var entries: [Entry] = []
    @State private var accounts: [OnePasswordCLI.Account] = []
    @State private var account: OnePasswordCLI.Account?
    @State private var vaults: [OnePasswordCLI.Vault] = []
    @State private var vault: OnePasswordCLI.Vault?
    @State private var draft: OnePasswordSelection?
    @State private var query = ""
    @State private var issue = ""
    @State private var recovery: Recovery?
    @State private var task: Task<Void, Never>?
    @State private var progress = ""
    @State private var damaged = false
    @State private var disconnecting = false
    @State private var removing: Entry?

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack(spacing: POS.posSpace12) {
                AppIcon(logo: nil, symbol: "key.fill", tint: .blue, size: 40,
                        applications: [PrivateItemApplication.bundle])
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(verbatim: "1Password").font(.posPage).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.posControl).foregroundStyle(Color.hint)
                }
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Group {
                if task == nil && recovery != nil {
                    guidance
                } else if task == nil {
                    content
                    if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextDanger).font(.posControl) }
                    actions
                } else {
                    Text(progress).foregroundStyle(Color.hint).padding(.vertical, POS.posSpace12)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .font(.posReading).foregroundStyle(Color.ink).tint(Color.iris)
        .padding(POS.posSpace24).frame(width: 540).background(Color.white)
        .privacySensitive()
        .onAppear { start() }
        .onReceive(lock.$phase) { phase in if phase != .unlocked { clear(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in clear() }
        .onDisappear { clear() }
        .alert(String(localized: "断开与 1Password 的连接？"), isPresented: $disconnecting) {
            Button(String(localized: "断开连接"), role: .destructive) {
                perform {
                    try await Self.index.removeAll()
                    try check()
                    showSaved([])
                    dismiss()
                }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "清除本机保存的登录项目索引。1Password 中的原项目和手动添加的私人链接都会保留。"))
        }
        .alert(String(localized: "从本机索引移除？"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button(String(localized: "移除"), role: .destructive) {
                perform {
                    let saved = try await Self.index.remove(item)
                    try check()
                    showSaved(saved)
                    if saved.isEmpty { dismiss() }
                }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { _ in Text(String(localized: "1Password 中的原项目会保留。")) }
    }

    private var subtitle: String {
        switch recovery {
        case .installApp, .installCLI: return String(localized: "连接设置")
        case .settings: return accounts.isEmpty ? String(localized: "连接未完成") : String(localized: "授权未完成")
        case .retry: return String(localized: "读取失败")
        case nil: break
        }
        switch step {
        case .saved: return entries.isEmpty ? String(localized: "登录项目") : String(localized: "已连接")
        case .accounts:
            if accounts.isEmpty { return String(localized: "连接设置") }
            return task != nil ? String(localized: "等待授权") : String(localized: "选择 1Password 账户")
        case .vaults: return task != nil ? String(localized: "登录项目") : String(localized: "选择保险库")
        case .logins: return String(localized: "选择登录项目")
        case .review: return String(localized: "同步预览")
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .saved:
            if !entries.isEmpty {
                search
                rows(entries.filter { matches($0.title) }) { item in
                    HStack {
                        Button { open(item.destination) } label: {
                            HStack {
                                Text(verbatim: item.title).lineLimit(1)
                                Spacer()
                                Image(systemName: "arrow.up.right").foregroundStyle(Color.hint)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(String(localized: "在 1Password 中打开"))
                        POSIconButton(symbol: "minus.circle", label: String(localized: "移除")) { removing = item }
                    }
                }
                note(String(localized: "点击项目在 1Password 中打开。项目只在这里可搜索，手动刷新时才会重新连接。"))
            }
        case .accounts:
            note(String(localized: "1Password 按账户授权。PersonOS 只请求列表，不请求密码、验证码或备注。"))
            rows(accounts) { user in
                choice(user.name) { loadVaults(user) }
            }
        case .vaults:
            note(String(localized: "选择一个保险库，查看其中的登录项目。只有勾选并确认后才会保存。"))
            rows(vaults) { box in
                choice(box.name, selected: entries.contains { $0.vaultID == box.id && $0.accountID == account?.id }) {
                    loadItems(box)
                }
            }
        case .logins:
            if let draft, let vault {
                HStack {
                    Text(verbatim: vault.name).font(.posTitle).lineLimit(1)
                    Spacer()
                    let count = draft.ids.count.formatted()
                    Text(String(localized: "已选 \(count)")).font(.posControl).foregroundStyle(Color.hint)
                }
                if draft.items.isEmpty {
                    note(String(localized: "这个保险库还没有可选的登录项目。"))
                } else {
                    search
                    rows(draft.items.filter { matches($0.title) }) { item in
                        Toggle(isOn: Binding(get: { self.draft?.ids.contains(item.id) == true }, set: { value in
                            if value { self.draft?.ids.insert(item.id) }
                            else { self.draft?.ids.remove(item.id) }
                        })) {
                            Text(verbatim: item.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }.toggleStyle(.checkbox)
                    }
                }
                note(String(localized: "只在本机钥匙串保存所选标题和定位标识。不请求密码、验证码或备注。"))
            }
        case .review:
            if let draft {
                if !draft.entries.isEmpty {
                    rows(draft.entries) { item in Text(verbatim: item.title).lineLimit(2) }
                }
                if draft.missing > 0 {
                    note(String(localized: "部分旧项目已不可用，确认后会从本机索引中移除。"))
                }
                note(String(localized: "本次选择将替换该保险库的本机索引，不影响其他保险库。项目不会进入时间线、全局搜索或 AI。"))
            }
        }
    }

    private var search: some View {
        HStack(spacing: POS.posSpace8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
            TextField(String(localized: "按名称搜索"), text: $query)
                .textFieldStyle(.plain).autocorrectionDisabled()
            if !query.isEmpty {
                POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清空搜索")) { query = "" }
            }
        }.padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton)
            .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
    }

    private func matches(_ title: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || title.localizedStandardContains(term)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func choice(_ name: String, selected: Bool = false, run: @escaping () -> Void) -> some View {
        Button(action: run) {
            HStack {
                Text(verbatim: name).lineLimit(1)
                Spacer()
                if selected { note(String(localized: "已连接")) }
                Image(systemName: "chevron.right").foregroundStyle(Color.hint)
            }.frame(minHeight: POS.posSizeButton).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder private func rows<T: Identifiable, Row: View>(_ items: [T], @ViewBuilder row: @escaping (T) -> Row) -> some View {
        if items.isEmpty {
            note(String(localized: "没有匹配结果")).padding(.vertical, POS.posSpace8)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        row(item).frame(minHeight: 38, alignment: .leading)
                    }
                }.padding(.trailing, POS.posSpace12)
            }.scrollBounceBehavior(.basedOnSize).frame(height: min(228, CGFloat(items.count) * 38))
        }
    }

    private var actions: some View {
        HStack(spacing: POS.posSpace12) {
            if step == .saved && (!entries.isEmpty || damaged) {
                Button(String(localized: "断开连接")) { disconnecting = true }
                    .buttonStyle(.plain).foregroundStyle(POS.posTextDanger)
            }
            Spacer()
            switch step {
            case .saved:
                if entries.isEmpty {
                    Button(String(localized: "重试")) { start() }
                } else {
                    Button(String(localized: "选择或刷新项目")) { connect() }.buttonStyle(POSChoice(primary: true))
                }
            case .accounts, .vaults:
                if step == .vaults && accounts.count > 1 {
                    Button(String(localized: "切换账户")) { vaults = []; account = nil; step = .accounts }
                }
                if !entries.isEmpty { Button(String(localized: "返回")) { showSaved(entries) } }
            case .logins:
                Button(String(localized: "上一步")) { draft = nil; query = ""; vault = nil; step = .vaults }
                Button(String(localized: "预览")) { query = ""; step = .review }
                    .buttonStyle(POSChoice(primary: true)).disabled(draft?.ids.isEmpty != false)
            case .review:
                Button(String(localized: "上一步")) { step = .logins }
                Button(String(localized: "确认同步")) { save() }.buttonStyle(POSChoice(primary: true))
            }
        }.buttonStyle(POSChoice())
    }

    @ViewBuilder private var guidance: some View {
        note(issue)
        HStack(spacing: POS.posSpace12) {
            if step == .vaults, vault != nil {
                Button(String(localized: "上一步")) { vault = nil; recovery = nil; issue = "" }
            } else if step == .accounts, accounts.count > 1 {
                Button(String(localized: "切换账户")) { account = nil; recovery = nil; issue = "" }
            } else if !entries.isEmpty {
                Button(String(localized: "返回")) { showSaved(entries) }
            }
            Spacer()
            switch recovery {
            case .installApp:
                Link(String(localized: "下载 1Password"), destination: URL(string: "https://1password.com/downloads/mac")!)
            case .installCLI:
                Link(String(localized: "安装官方 CLI"), destination: URL(string: "https://www.1password.dev/cli/get-started")!)
            case .settings:
                Button(String(localized: "打开 1Password 设置")) {
                    open(URL(string: "onepassword://settings/developers")!)
                }
            case .retry, nil: EmptyView()
            }
            Button(String(localized: "重试")) { retry() }.buttonStyle(POSChoice(primary: true))
        }.buttonStyle(POSChoice())
    }

    private func retry() {
        recovery = nil
        if step == .vaults, let vault, account != nil {
            loadItems(vault)
        } else if step == .accounts, let account {
            loadVaults(account)
        } else {
            connect()
        }
    }

    private func start() {
        perform {
            let saved = try await Self.index.load()
            try check()
            showSaved(saved)
            if saved.isEmpty { try await readAccounts() }
        }
    }

    private func connect() {
        reset()
        perform { try await readAccounts() }
    }

    private func readAccounts() async throws {
        step = .accounts
        progress = String(localized: "正在连接 1Password…")
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: PrivateItemApplication.bundle),
              await Task.detached(priority: .userInitiated, operation: {
                  PrivateItemApplication.verified(app)
              }).value else { throw PrivateItemLinksError.unavailable }
        try check()
        let users = try await OnePasswordCLI.accounts()
        try check()
        guard !users.isEmpty else { throw OnePasswordCLI.Failure.unavailable }
        accounts = users
        if users.count == 1 { try await readVaults(users[0]) }
    }

    private func loadVaults(_ user: OnePasswordCLI.Account) {
        perform { try await readVaults(user) }
    }

    private func readVaults(_ user: OnePasswordCLI.Account) async throws {
        account = user
        progress = String(localized: "请在 1Password 中授权。PersonOS 只请求列表，不请求密码、验证码或备注。")
        let boxes = try await OnePasswordCLI.vaults(account: user.id)
        try check()
        guard !boxes.isEmpty else {
            issue = String(localized: "这个账户没有可访问的保险库。")
            return
        }
        vaults = boxes
        step = .vaults
    }

    private func loadItems(_ box: OnePasswordCLI.Vault) {
        guard let account else { return }
        perform {
            vault = box
            progress = String(localized: "正在读取登录项目列表…")
            let items = try await OnePasswordCLI.logins(account: account.id, vault: box.id)
            try check()
            draft = OnePasswordSelection(account: account.id, vault: box.id, items: items, saved: entries)
            query = ""
            step = .logins
        }
    }

    private func save() {
        guard step == .review, let draft, !draft.ids.isEmpty else { return }
        perform {
            let saved = try await Self.index.replace(account: draft.account, vault: draft.vault, with: draft.entries)
            try check()
            showSaved(saved)
        }
    }

    private func open(_ url: URL) {
        let message = recovery == nil ? "" : issue
        perform {
            try await PrivateItemApplication.open(url, lock: lock)
            try check()
            issue = message
        }
    }

    private func showSaved(_ saved: [Entry]) {
        reset()
        entries = saved
        connected = !saved.isEmpty
    }

    private func check() throws {
        guard !Task.isCancelled && lock.unlocked else { throw CancellationError() }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard task == nil, lock.unlocked else { return }
        issue = ""
        progress = String(localized: "正在处理…")
        task = Task { @MainActor in
            defer { if !Task.isCancelled { task = nil } }
            do {
                try check()
                try await action()
            } catch {
                guard !Task.isCancelled, lock.unlocked else { return }
                switch error {
                case PrivateItemLinksError.unavailable:
                    recovery = .installApp
                    issue = String(localized: "请安装并登录官方 1Password 8 桌面应用。")
                case OnePasswordCLI.Failure.missing, OnePasswordCLI.Failure.untrusted:
                    recovery = .installCLI
                    issue = String(localized: "未找到签名有效的 1Password CLI。请从官网下载并安装，然后重试。")
                case OnePasswordCLI.Failure.unavailable, OnePasswordCLI.Failure.timeout:
                    recovery = .settings
                    // The CLI does not distinguish a dismissed prompt from a
                    // refusal. Once accounts loaded, offer the same step again.
                    if accounts.isEmpty {
                        issue = String(localized: "未能读取账户。请登录并解锁 1Password，必要时在「设置 → 开发者」检查 CLI 集成。")
                    } else if case OnePasswordCLI.Failure.timeout = error {
                        issue = String(localized: "1Password 授权超时，请重试。")
                    } else {
                        issue = String(localized: "请点「重试」，然后在 1Password 中确认授权。")
                    }
                case OnePasswordCLI.Failure.invalid:
                    recovery = .retry
                    issue = String(localized: "未能核对 1Password 返回的列表。请更新官方 CLI 并重试。")
                case OnePasswordIndex.Failure.tooLarge:
                    issue = String(localized: "本机索引已满，请减少所选项目。")
                case OnePasswordIndex.Failure.invalid:
                    issue = String(localized: "所选项目无法保存，请重新选择。")
                case OnePasswordIndex.Failure.damaged:
                    reset()
                    damaged = true
                    issue = String(localized: "无法打开本机索引。可以断开连接后重新选择。")
                default:
                    issue = String(localized: "无法读写本机钥匙串，请解锁后重试。")
                }
            }
        }
    }

    private func reset() {
        accounts = []
        account = nil
        vaults = []
        vault = nil
        draft = nil
        query = ""
        issue = ""
        recovery = nil
        damaged = false
        step = .saved
    }

    private func clear() {
        task?.cancel()
        task = nil
        entries = []
        removing = nil
        reset()
    }
}
