import AppKit
import SwiftUI

/// Clear only the secret this process placed on the local pasteboard.
@MainActor enum AgentClipboard {
    private static var change: Int?
    static func copy(_ value: String) -> Bool {
        let board = NSPasteboard.general
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        guard item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              item.setString(value, forType: .string), board.writeObjects([item]) else { return false }
        let written = board.changeCount
        change = written
        Task {
            try? await Task.sleep(for: .seconds(60))
            if change == written { clear() }
        }
        return true
    }

    static func clear() {
        if let change, NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        change = nil
    }
}

struct AgentTrustSettings: View {
    @ObservedObject var access: LocalAccess
    @State private var adding = false
    @State private var issue = ""
    @State private var copied = false

    var body: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "AI 专用凭据"), icon: "key") {
                Button(String(localized: "新建凭据")) { adding = true }.buttonStyle(POSChoice()).disabled(!access.enabled)
            }
            VStack(alignment: .leading, spacing: 12) {
                Text(String(localized: "每个 AI 使用独立凭据。默认仅允许一次。你可以在 Mac 上允许同一请求重读已选摘录，最长 1 小时，锁定即失效。"))
                    .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
                if copied { Text(String(localized: "已复制凭据，请在 60 秒内存入密码管理器。")).foregroundStyle(Color.iris) }
                if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
                ForEach(access.identities) { identity in
                    HStack {
                        Text(verbatim: identity.label).lineLimit(2)
                        Spacer()
                        Button(String(localized: "撤销凭据")) {
                            do { try access.removeIdentity(id: identity.id); issue = ""; copied = false }
                            catch { issue = (error as? LinkFailure)?.reason ?? String(localized: "撤销失败，请重试。") }
                        }.buttonStyle(POSChoice()).help(String(localized: "同时结束该凭据的限时授权和待审批申请"))
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    ForEach(access.grants) { grant in
                        let seconds = max(0, Int(ceil(grant.expires - clock.date.timeIntervalSince1970)))
                        let scope = ContextScope(rawValue: grant.scope)?.settingsTitle ?? grant.scope
                        Rule()
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: grant.identity).font(.posTitle)
                                Text(verbatim: grant.purpose)
                                Text(verbatim: String(localized: "\(scope) · \(grant.query) · 已选 \(grant.count.formatted()) 条 · 上限 \(grant.limit.formatted()) 条"))
                                Text(verbatim: String(localized: "剩余 \(String(seconds / 60)) 分 \(String(seconds % 60)) 秒 · 仅原摘录"))
                                    .font(.posMeta.monospacedDigit()).foregroundStyle(Color.muted)
                            }.font(.posControl)
                            Spacer()
                            Button(String(localized: "结束授权")) {
                                do { try access.revokeGrant(id: grant.id); issue = "" }
                                catch { issue = String(localized: "授权已结束。") }
                            }.buttonStyle(POSChoice())
                        }
                    }
                }
            }.padding(.vertical, 12)
        }.sheet(isPresented: $adding) {
            AddAgentIdentity(access: access, copied: $copied)
        }.task(id: copied) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(60)); copied = false } catch {}
        }
    }
}

private struct AddAgentIdentity: View {
    @ObservedObject var access: LocalAccess
    @Binding var copied: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var working = false
    @State private var warning = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "新建专用凭据")).font(.posSection)
            TextField(String(localized: "名称，例如 Codex 工作区"), text: $name)
            Text(String(localized: "凭据只复制一次。请存入密码管理器，勿发给 AI 或写入代码。任何持有人都能以此身份申请读取，并使用你给它的限时授权。"))
            Text(String(localized: "Codex 插件可注入 PERSONOS_CODEX_TOKEN。其他 MCP 和 CLI 请用 --credential-env 指定专用环境变量名，详见接入说明。"))
                .foregroundStyle(Color.hint).textSelection(.enabled)
            if !warning.isEmpty { Text(warning).foregroundStyle(POS.posTextWarning) }
            HStack {
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Spacer()
                Button { create() } label: {
                    Label(String(localized: "创建并复制"), systemImage: "touchid")
                }.buttonStyle(POSChoice(primary: true)).disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.font(.posBody).padding(24).frame(width: 440).background(.white)
            .disabled(working).interactiveDismissDisabled(working)
    }

    private func create() {
        working = true
        Task {
            defer { working = false }
            do {
                let token = try await access.createIdentity(name: name)
                copied = AgentClipboard.copy(token)
                if copied { dismiss() }
                else { warning = String(localized: "凭据已创建，复制失败。请撤销凭据后重新创建。") }
            } catch { warning = (error as? LinkFailure)?.reason ?? String(localized: "未完成验证，请重试。") }
        }
    }
}
