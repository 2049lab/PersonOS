import AppKit
import SwiftUI

@MainActor struct PrivateItemLinksPanel: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var lock: AppLock
    @State private var items: [PrivateItemLink] = []
    @State private var alias = ""
    @State private var draft: PrivateItemReference?
    @State private var removing: PrivateItemLink?
    @State private var issue = ""
    @State private var work: Task<Void, Never>?

    private static let store = PrivateItemLinks(storage: PrivateItemKeychain(
        bundle: Bundle.main.bundleIdentifier ?? "com.personos.local", library: Library.support))

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(String(localized: "1Password 私人链接")).font(.posPage).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(String(localized: "完成")) { dismiss() }
                    .buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
            }
            Text(String(localized: "在 1Password 中打开项目，点「…」选择「复制私人链接」，然后在这里粘贴。"))
                .fixedSize(horizontal: false, vertical: true)
            editor.disabled(work != nil)
            if !issue.isEmpty {
                Text(issue).foregroundStyle(POS.posTextDanger).fixedSize(horizontal: false, vertical: true)
            }
            if !items.isEmpty {
                ScrollView {
                    POSFormGroup {
                        ForEach(items) { item in
                            HStack(spacing: POS.posSpace12) {
                                Text(verbatim: item.alias).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button(String(localized: "在 1Password 中打开")) { open(item) }
                                    .buttonStyle(POSChoice())
                                POSIconButton(symbol: "trash", label: String(localized: "移除链接")) { removing = item }
                            }
                            .frame(minHeight: POS.posSizeRow)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: min(CGFloat(items.count) * (POS.posSizeRow + 1), 236))
                .disabled(work != nil)
            }
            Text(String(localized: "别名和链接仅存于本机钥匙串，不进入搜索、备份或 AI。PersonOS 不读取保险库内容。"))
                .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        }
        .font(.posControl).foregroundStyle(Color.ink).padding(POS.posSpace24).frame(width: 544)
        .privacySensitive()
        .alert(String(localized: "移除这个私人链接？"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button(String(localized: "移除链接"), role: .destructive) {
                perform { try await Self.store.remove(item) }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { _ in
            Text(String(localized: "1Password 中的原项目会保留。"))
        }
        .onAppear { perform { try await Self.store.load() } }
        .onReceive(lock.$phase) { phase in
            if phase != .unlocked { clear(); dismiss() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in clear() }
        .onDisappear { clear() }
    }

    private var editor: some View {
        HStack(spacing: POS.posSpace8) {
            TextField(String(localized: "别名（请勿填写密码）"), text: $alias)
                .textFieldStyle(.roundedBorder).controlSize(.large).autocorrectionDisabled()
            Button {
                guard lock.unlocked else { return }
                // Only this explicit action reads the pasteboard. Never display or keep rejected text.
                draft = NSPasteboard.general.string(forType: .string).flatMap(PrivateItemReference.init)
                issue = draft == nil ? String(localized: "请粘贴 1Password 的私人链接，不支持公开分享链接。") : ""
            } label: {
                if draft != nil {
                    Label(String(localized: "重新粘贴"), systemImage: "checkmark")
                } else {
                    Text(String(localized: "粘贴私人链接"))
                }
            }.buttonStyle(POSChoice())
            Button(String(localized: "添加")) {
                guard let draft else { return }
                let name = alias
                perform(resetEditor: true) {
                    try await Self.store.add(PrivateItemLink(alias: name, reference: draft))
                }
            }
            .buttonStyle(POSChoice(primary: true))
            .disabled(draft == nil || alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func open(_ item: PrivateItemLink) {
        perform {
            try await PrivateItemApplication.open(item.reference.destination, lock: lock)
            return items
        }
    }

    private func perform(resetEditor: Bool = false, _ action: @escaping @MainActor () async throws -> [PrivateItemLink]) {
        guard work == nil, lock.unlocked else { return }
        issue = ""
        work = Task { @MainActor in
            defer { if !Task.isCancelled { work = nil } }
            do {
                let result = try await action()
                guard !Task.isCancelled, lock.unlocked else { return }
                items = result
                if resetEditor { draft = nil; alias = "" }
            } catch {
                guard !Task.isCancelled, lock.unlocked else { return }
                switch error as? PrivateItemLinksError {
                case .alias: issue = String(localized: "请填写 1 到 48 个字的别名，不要填写网址。")
                case .duplicate: issue = String(localized: "此别名或私人链接已添加。")
                case .unavailable: issue = String(localized: "无法打开项目，请确认已安装官方 1Password 8。")
                default: issue = String(localized: "无法读写本机钥匙串，请解锁后重试。")
                }
            }
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        items = []
        draft = nil
        alias = ""
        issue = ""
        removing = nil
    }
}

extension PrivateItemApplication {
    /// Keep private references out of the browser, recent items and unverified scheme handlers.
    @MainActor static func open(_ destination: URL, lock: AppLock) async throws {
        guard destination.scheme == "onepassword" else { throw PrivateItemLinksError.unavailable }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: PrivateItemApplication.bundle),
              await Task.detached(priority: .userInitiated, operation: {
                  PrivateItemApplication.verified(app)
              }).value else { throw PrivateItemLinksError.unavailable }
        try Task.checkCancellation()
        guard lock.unlocked else { throw CancellationError() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        do {
            _ = try await NSWorkspace.shared.open([destination], withApplicationAt: app,
                                                  configuration: configuration)
        } catch { throw PrivateItemLinksError.unavailable }
    }
}
