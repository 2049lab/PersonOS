import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum HubPicker {
    case source, package, folder

    @MainActor static func choose(_ selection: Self) -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = selection == .package
        panel.prompt = String(localized: "选择")
        switch selection {
        case .source:
            panel.title = String(localized: "选择本地市场")
            panel.message = String(localized: "请选择包含 index.json 的 Hub 根目录。")
        case .package:
            panel.title = String(localized: "本地安装")
            panel.message = String(localized: "选择插件文件夹、ZIP 包或 connector.json，确认后才会安装。")
            panel.allowedContentTypes = [.folder, .zip, .json]
            panel.prompt = String(localized: "检查插件")
        case .folder:
            panel.title = String(localized: "选择要持续采集的文件夹")
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Keep short sheets at their content height and long addresses within the window.
struct HubSheetContent<Content: View>: View {
    let limit: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }.frame(height: limit)
        }
        .frame(maxHeight: limit, alignment: .top)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct HubSourceManager: View {
    @ObservedObject var hub: HubStore
    let select: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var removing: HubSource?

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace24) {
            HStack {
                Text(String(localized: "管理市场")).font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if hub.busy { ProgressView().controlSize(.small) }
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HubSheetContent(limit: 188) {
                VStack(spacing: POS.posSpace16) {
                    ForEach(hub.sources) { source in sourceRow(source) }
                }
            }
            Rule()
            VStack(alignment: .leading, spacing: POS.posSpace12) {
                Text(String(localized: "添加市场")).font(.system(size: 18, weight: .semibold))
                TextField(String(localized: "粘贴 Git 仓库的 HTTPS 地址"), text: $address)
                    .textFieldStyle(.plain).font(.posTitle)
                    .padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace40)
                    .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                    .disabled(hub.busy)
                if hub.issue.isEmpty {
                    Text(String(localized: "请勿在地址中填写账号、密码或令牌。")).foregroundStyle(Color.hint)
                } else {
                    Text(hub.issue).foregroundStyle(POS.posTextWarning).lineLimit(3).help(hub.issue)
                }
            }
            HStack {
                Button {
                    if let url = HubPicker.choose(.source) { address = url.path }
                } label: {
                    Label(String(localized: "选择本地目录"), systemImage: "folder").font(.posTitle)
                }.buttonStyle(POSChoice())
                Spacer()
                Button(action: add) { Text(String(localized: "添加市场")).font(.posTitle) }
                    .buttonStyle(POSChoice(primary: true))
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(hub.busy)
        }
        .padding(POS.posSpace24).frame(width: 510)
        .background(Color.white).buttonStyle(.plain).foregroundStyle(Color.ink)
        .font(.system(size: 15)).tint(Color.iris)
        .alert(String(localized: "移除市场？"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { source in
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "移除"), role: .destructive) { Task { await hub.removeSource(source) } }
        } message: { source in
            Text(String(localized: "将停止从 \(source.address) 获取更新。已安装的插件会保留，采集仍会继续。"))
        }
    }

    private func sourceRow(_ source: HubSource) -> some View {
        HStack(alignment: .top, spacing: POS.posSpace12) {
            Image(systemName: source.address.hasPrefix("/") ? "folder" : "globe")
                .font(.system(size: 21)).foregroundStyle(Color.iris)
                .frame(width: POS.posSpace40, height: POS.posSpace40)
                .background(Color.lavender, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack {
                    Text(source.displayName).font(.system(size: 17, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if source.isDefault {
                        Text(String(localized: "默认")).foregroundStyle(Color.muted)
                    } else {
                        Button(String(localized: "移除")) { removing = source }
                            .foregroundStyle(POS.posTextDanger).disabled(hub.busy)
                            .accessibilityLabel(String(localized: "移除\(source.displayName)"))
                    }
                }
                Text(source.address).foregroundStyle(Color.hint).textSelection(.enabled)
                if !source.issue.isEmpty { Text(source.displayIssue).foregroundStyle(POS.posTextWarning) }
            }
        }
    }

    private func add() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = Set(hub.sources.map(\.id))
        Task {
            await hub.addSource(value)
            if let added = hub.sources.first(where: { !previous.contains($0.id) }) {
                address = ""
                if added.issue.isEmpty {
                    select(added.id)
                    dismiss()
                }
            }
        }
    }
}

enum HubReview: Identifiable {
    case install(HubEntry, localURL: URL? = nil)
    case remove(HubEntry), connect(HubEntry, URL), disconnect(HubEntry)

    var item: HubEntry {
        switch self {
        case .install(let item, _), .remove(let item), .connect(let item, _), .disconnect(let item): item
        }
    }

    var localURL: URL? {
        if case .install(_, let url) = self { return url }
        return nil
    }

    var useInstalled: Bool {
        if case .install = self { return false }
        return true
    }

    var id: String { item.id }
    var destructive: Bool {
        switch self {
        case .remove, .disconnect: true
        default: false
        }
    }

    var action: String {
        switch self {
        case .install: item.isUpdate ? String(localized: "信任并更新") : String(localized: "信任并安装")
        case .remove: String(localized: "卸载")
        case .connect: String(localized: "允许采集")
        case .disconnect: String(localized: "停止采集")
        }
    }
}

/// Only an explicit confirmation can change the reviewed package or its collection grant.
struct HubReviewView: View {
    let change: HubReview
    let confirm: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var expanded = false

    private var item: HubEntry { change.item }
    private var title: String {
        let name = item.displayName
        return switch change {
        case .install: item.isUpdate ? String(localized: "更新「\(name)」？") : String(localized: "安装「\(name)」？")
        case .remove: String(localized: "卸载「\(name)」？")
        case .connect: String(localized: "允许「\(name)」读取文件？")
        case .disconnect: String(localized: "停止「\(name)」的采集？")
        }
    }
    private var origin: String {
        change.localURL?.path ?? (item.source.address.isEmpty ? item.source.displayName : item.source.address)
    }
    private var formats: [String] {
        (change.useInstalled ? item.installedExtensions : item.package.runtime?.extensions) ?? []
    }
    private var canConfirm: Bool {
        if case .install = change { return item.canInstall }
        return true
    }

    private var reviewVersion: String {
        change.useInstalled ? item.installedVersion ?? item.package.version : item.marketVersion
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 12) {
                HubBadge(item: item, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 19, weight: .semibold))
                        .lineLimit(2).accessibilityAddTraits(.isHeader)
                    Text(verbatim: item.publisher(useInstalled: change.useInstalled).label)
                        .foregroundStyle(Color.hint).lineLimit(2).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Text(verbatim: reviewVersion).monospacedDigit().foregroundStyle(Color.hint)
                    .lineLimit(2).truncationMode(.middle).help(reviewVersion)
            }
            HubSheetContent(limit: 335) {
                VStack(alignment: .leading, spacing: 16) {
                    scope
                    if expanded {
                        Rule()
                        details
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text(expanded ? String(localized: "收起详情") : String(localized: "查看详情"))
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .medium))
                    }.foregroundStyle(Color.hint)
                }.buttonStyle(.plain).accessibilityValue(expanded ? String(localized: "已展开") : String(localized: "已收起"))
                Spacer()
                Button { dismiss() } label: { Text(String(localized: "取消")).font(.posTitle) }
                    .buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                if canConfirm {
                    Button(action: confirm) { Text(change.action).font(.posTitle) }
                        .buttonStyle(POSChoice(primary: true, danger: change.destructive))
                }
            }
        }
        .font(.system(size: 14)).padding(24).frame(width: HubLabels.chinese ? 466 : 540)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
    }

    @ViewBuilder private var scope: some View {
        switch change {
        case .install:
            if !item.canInstall {
                Text(item.reason.isEmpty ? String(localized: "此插件无法安装。") : item.displayReason).foregroundStyle(POS.posTextWarning)
            } else {
                VStack(alignment: .leading, spacing: 11) {
                    if !item.addedPermissions.isEmpty {
                        fact(String(localized: "新增权限"), item.addedPermissions.map {
                            $0 == "network" ? String(localized: "访问网络") : HubLabels.permissions[$0] ?? $0
                        }.joined(separator: HubLabels.separator))
                    }
                    if let disclosure = item.displayDisclosure {
                        fact(String(localized: "读取范围"), disclosure.reads)
                        fact(String(localized: "保存内容"), disclosure.saves)
                    } else {
                        fact(String(localized: "读取范围"), item.summary)
                        fact(item.hasRecordPolicy ? String(localized: "保存内容") : String(localized: "数据来源"),
                             item.hasRecordPolicy ? String(localized: "按自定义规则筛选和整理") : item.dataSources)
                    }
                    if !item.isUpdate { fact(String(localized: "同步频率"), item.collectionCadence) }
                    if item.folderProfile && item.isUpdate && !formats.isEmpty {
                        fact(String(localized: "文件格式"), formats.joined(separator: HubLabels.separator))
                    }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: 12))
                if item.package.runtime?.type == "python-worker-v1" && (item.isLocal || !item.source.isDefault) {
                    Label(String(localized: "此插件会以你的用户权限运行 Python 脚本。"), systemImage: "terminal")
                }
                if item.isUpdate {
                    Text(String(localized: "更新后需重新授权，已有记录会保留。")).foregroundStyle(Color.hint)
                }
            }
        case .remove:
            Text(String(localized: "卸载后会断开连接并停止采集。已采集的数据会保留。"))
        case .connect(_, let folder):
            HubCollectionPreview(item: item)
            Text(folder.path).textSelection(.enabled)
        case .disconnect:
            Text(String(localized: "将停止检查文件夹，已采集的数据会保留。"))
            if let path = item.folder { Text(path).textSelection(.enabled) }
        }
    }

    private var details: some View {
        let digest = change.useInstalled ? item.installedDigest ?? item.digest : item.digest
        return VStack(alignment: .leading, spacing: 12) {
            if case .install = change {
                if item.isUpdate {
                    if item.collectionScopeChanged, let previous = item.displayInstalledDisclosure {
                        fact(String(localized: "原先读取"), previous.reads)
                        fact(String(localized: "原先保存"), previous.saves)
                    }
                    fact(String(localized: "同步频率"), item.collectionCadence)
                }
                if let disclosure = item.displayDisclosure { fact(String(localized: "记录示例"), disclosure.example) }
            }
            if let links = item.publisher(useInstalled: change.useInstalled).links {
                HStack(spacing: 18) {
                    Link(String(localized: "源码"), destination: links.code)
                    Link(String(localized: "版本历史"), destination: links.history)
                    Link(String(localized: "反馈"), destination: links.feedback)
                }.foregroundStyle(Color.iris)
            }
            fact(String(localized: "插件标识"), item.package.id)
            fact(String(localized: "安装来源"), origin)
            if change.useInstalled && item.updateAvailable {
                if let permissions = item.installedPermissions {
                    fact(String(localized: "声明权限"), HubLabels.text(permissions, HubLabels.permissions))
                }
            } else {
                fact(String(localized: "声明权限"), HubLabels.text(item.package.permissions, HubLabels.permissions))
                fact(String(localized: "采集方式"), HubLabels.text(item.package.collection, HubLabels.collection))
                fact(String(localized: "数据来源"), item.dataSources)
            }
            if !digest.isEmpty { fact(String(localized: "校验值"), digest) }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label).foregroundStyle(Color.hint).fixedSize().frame(width: HubLabels.chinese ? 58 : 136, alignment: .leading)
            Text(verbatim: value).foregroundStyle(Color.ink).textSelection(.enabled).lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityElement(children: .combine)
    }
}
