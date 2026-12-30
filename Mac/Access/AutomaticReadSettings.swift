import SwiftUI

private let supportedApps: [LocalAgent] = [.codex, .claude]

struct AutomaticReadRow: View {
    @ObservedObject var access: LocalAccess
    @State private var editing = false

    private var summary: String {
        guard access.enabled else { return String(localized: "本机 AI 读取已关闭") }
        let apps = supportedApps.filter { !access.automaticScopes(for: $0).isEmpty }
        guard let first = apps.first else { return String(localized: "逐次确认") }
        if apps.count == 1 { return String(localized: "\(first.name) · \(access.automaticScopes(for: first).count.formatted()) 类") }
        return String(localized: "\(apps.count.formatted()) 个应用")
    }

    var body: some View {
        POSNavigationRow(title: String(localized: "免确认读取"), icon: "checkmark.seal", value: summary) { editing = true }
            .sheet(isPresented: $editing) {
                AutomaticReadSettings(access: access).preferredColorScheme(.light)
            }
    }
}

private struct AutomaticReadSettings: View {
    @ObservedObject var access: LocalAccess
    @Environment(\.dismiss) private var dismiss
    @State private var plugin: LocalAgent
    @State private var draft: Set<ContextScope>?
    @State private var switchingTo: LocalAgent?
    @State private var saving = false
    @State private var warning = ""

    private let originals: [ContextScope] = [.web, .session, .note, .file, .audio]
    private var scopes: [ContextScope] { ContextScope.allCases.filter { $0 != .all } }
    private var saved: Set<ContextScope> { access.automaticScopes(for: plugin) }
    private var selection: Set<ContextScope> { draft ?? saved }
    private var expanding: Bool { !selection.isSubset(of: saved) }

    init(access: LocalAccess) {
        self.access = access
        let active = supportedApps.first { !access.automaticScopes(for: $0).isEmpty }
        _plugin = State(initialValue: active ?? .codex)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(String(localized: "免确认读取")).font(.posSection)
                Spacer()
                Picker(String(localized: "应用"), selection: Binding(get: { plugin }, set: select)) {
                    ForEach(supportedApps) { Text($0.name).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            note(String(localized: "插件须由通过签名验证的 \(plugin.name) 直接启动。仅自报名称的请求、新应用和远端读取仍需确认。"))
            HStack {
                Text(selection.isEmpty ? String(localized: "尚未选择类别") : String(localized: "已选 \(selection.count.formatted()) 类摘录"))
                    .font(.posTitle)
                Spacer()
                Button(String(localized: "逐次确认")) { update([]) }.disabled(selection.isEmpty)
                Button(String(localized: "全选")) { update(Set(scopes)) }.disabled(!access.enabled || selection.count == scopes.count)
            }.buttonStyle(POSChoice())
            HStack(alignment: .top, spacing: POS.posSpace24) {
                group(String(localized: "原件"), originals)
                group(String(localized: "整理与关联资料"), scopes.filter { !originals.contains($0) })
            }
            .padding(POS.posSpace16)
            .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
            if access.enabled {
                note(String(localized: "可读取所选类别的现有和新增摘录。选齐五类原件后也可跨类搜索。锁定 PersonOS 时暂停，每次读取都记入审计。"))
            } else {
                note(String(localized: "本机 AI 读取已关闭。可在「设置 → AI 与设备」中重新开启，现在仍可缩小范围。"))
            }
            if !warning.isEmpty { Text(warning).foregroundStyle(POS.posTextWarning) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(action: save) {
                    if expanding { Label(String(localized: "验证并保存"), systemImage: "touchid") }
                    else { Text(String(localized: "保存")) }
                }.buttonStyle(POSChoice(primary: true)).keyboardShortcut(.defaultAction)
                    .disabled(selection == saved || (expanding && !access.enabled))
            }
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 500).background(POS.posSurfacePaper)
        .disabled(saving).interactiveDismissDisabled(saving)
        .alert(String(localized: "放弃对 \(plugin.name) 的更改？"), isPresented: Binding(
            get: { switchingTo != nil }, set: { if !$0 { switchingTo = nil } }
        ), presenting: switchingTo) { next in
            Button(String(localized: "放弃更改"), role: .destructive) { draft = nil; plugin = next; warning = "" }
            Button(String(localized: "取消"), role: .cancel) {}
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func group(_ title: String, _ items: [ContextScope]) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(title).font(.posMeta).foregroundStyle(Color.hint)
            ForEach(items, id: \.self) { scope in
                Toggle(scope.settingsTitle, isOn: Binding(get: { selection.contains(scope) }, set: { enabled in
                    update(enabled ? selection.union([scope]) : selection.subtracting([scope]))
                })).toggleStyle(.checkbox)
                    .disabled(!access.enabled && !saved.contains(scope))
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func select(_ next: LocalAgent) {
        guard plugin != next else { return }
        guard selection == saved else { switchingTo = next; return }
        draft = nil
        warning = ""
        plugin = next
    }

    private func update(_ scopes: Set<ContextScope>) {
        draft = scopes
        warning = ""
    }

    private func save() {
        saving = true
        warning = ""
        Task {
            defer { saving = false }
            do {
                try await access.setAutomaticScopes(selection, for: plugin)
                dismiss()
            } catch {
                warning = (error as? LinkFailure)?.reason ?? String(localized: "未能保存，请重试。")
            }
        }
    }
}

// ContextScope.title is also used in source metadata. Keep settings labels separate.
extension ContextScope {
    var settingsTitle: String {
        switch self {
        case .all: String(localized: "所有原件")
        case .note, .file, .audio, .session: category.title
        case .web: String(localized: "网页剪藏")
        case .memory: SectionID.memory.title
        case .library: String(localized: "连接器资料")
        case .matter: String(localized: "事项")
        case .goal: String(localized: "目标")
        case .person: String(localized: "人物")
        case .day: String(localized: "按天回顾")
        }
    }
}
