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
        panel.prompt = "选择"
        switch selection {
        case .source:
            panel.title = "选择本地市场"
            panel.message = "请选择包含 index.json 的 Hub 根目录。"
        case .package:
            panel.title = "本地安装"
            panel.message = "选择插件文件夹、ZIP 包或 connector.json，确认后才会安装。"
            panel.allowedContentTypes = [.folder, .zip, .json]
            panel.prompt = "检查插件"
        case .folder:
            panel.title = "选择要持续采集的文件夹"
        }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Keep short sheets at their content height and long addresses within the window.
private struct HubSheetContent<Content: View>: View {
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
                Text("管理市场").font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if hub.busy { ProgressView().controlSize(.small) }
                POSIconButton(symbol: "xmark", label: "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HubSheetContent(limit: 188) {
                VStack(spacing: POS.posSpace16) {
                    ForEach(hub.sources) { source in sourceRow(source) }
                }
            }
            Rule()
            VStack(alignment: .leading, spacing: POS.posSpace12) {
                Text("添加市场").font(.system(size: 18, weight: .semibold))
                TextField("粘贴 Git 仓库的 HTTPS 地址", text: $address)
                    .textFieldStyle(.plain).font(.posTitle)
                    .padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace40)
                    .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                    .disabled(hub.busy)
                if hub.issue.isEmpty {
                    Text("请勿在地址中填写账号、密码或令牌。").foregroundStyle(Color.hint)
                } else {
                    Text(hub.issue).foregroundStyle(POS.posTextWarning).lineLimit(3).help(hub.issue)
                }
            }
            HStack {
                Button {
                    if let url = HubPicker.choose(.source) { address = url.path }
                } label: {
                    Label("选择本地目录", systemImage: "folder").font(.posTitle)
                }.buttonStyle(POSChoice())
                Spacer()
                Button(action: add) { Text("添加市场").font(.posTitle) }
                    .buttonStyle(POSChoice(primary: true))
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.disabled(hub.busy)
        }
        .padding(POS.posSpace24).frame(width: 510)
        .background(Color.white).buttonStyle(.plain).foregroundStyle(Color.ink)
        .font(.system(size: 15)).tint(Color.iris)
        .alert("移除市场？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { source in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) { Task { await hub.removeSource(source) } }
        } message: { source in
            Text("将停止从 \(source.address) 获取更新。已安装的插件会保留，采集仍会继续。")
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
                    Text(source.name).font(.system(size: 17, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if source.isDefault {
                        Text("默认").foregroundStyle(Color.muted)
                    } else {
                        Button("移除") { removing = source }
                            .foregroundStyle(POS.posTextDanger).disabled(hub.busy)
                            .accessibilityLabel("移除" + source.name)
                    }
                }
                Text(source.address).foregroundStyle(Color.hint).textSelection(.enabled)
                if !source.issue.isEmpty { Text(source.issue).foregroundStyle(POS.posTextWarning) }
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
        case .install: item.isUpdate ? "信任并更新" : "信任并安装"
        case .remove: "卸载"
        case .connect: "允许采集"
        case .disconnect: "停止采集"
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
        let name = "「\(item.displayName)」"
        return switch change {
        case .install: (item.isUpdate ? "更新" : "安装") + name + "？"
        case .remove: "卸载" + name + "？"
        case .connect: "允许" + name + "读取文件？"
        case .disconnect: "停止" + name + "的采集？"
        }
    }
    private var origin: String {
        change.localURL?.path ?? (item.source.address.isEmpty ? item.source.name : item.source.address)
    }
    private var formats: [String] {
        (change.useInstalled ? item.installedExtensions : item.package.runtime?.extensions) ?? []
    }
    private var canConfirm: Bool {
        if case .install = change { return item.canInstall }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            HStack(spacing: POS.posSpace12) {
                HubBadge(item: item, size: POS.posSpace48)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(title)
                        .font(.system(size: 22, weight: .semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                    Text(origin).font(.system(size: 15)).foregroundStyle(Color.hint)
                        .textSelection(.enabled).lineLimit(2).truncationMode(.middle).help(origin)
                        .accessibilityLabel("插件源 " + origin)
                }
            }
            HubSheetContent(limit: 320) {
                VStack(alignment: .leading, spacing: POS.posSpace16) {
                    scope
                    DisclosureGroup("插件详情", isExpanded: $expanded) {
                        details.padding(.top, POS.posSpace12)
                    }
                    .font(.system(size: 15, weight: .medium)).foregroundStyle(Color.hint)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: POS.posSpace12) {
                Spacer()
                Button { dismiss() } label: { Text("取消").font(.posTitle) }
                    .buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                if canConfirm {
                    Button(action: confirm) { Text(change.action).font(.posTitle) }
                        .buttonStyle(POSChoice(primary: true, danger: change.destructive))
                }
            }
        }
        .font(.system(size: 16)).padding(POS.posSpace24).frame(width: 510)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
    }

    @ViewBuilder private var scope: some View {
        switch change {
        case .install:
            if !item.canInstall {
                Text(item.reason.isEmpty ? "此插件无法安装。" : item.reason).foregroundStyle(POS.posTextWarning)
            } else {
                if item.package.runtime?.type == "python-worker-v1" {
                    VStack(alignment: .leading, spacing: POS.posSpace8) {
                        Label("仅安装完全信任的插件", systemImage: "exclamationmark.triangle")
                            .font(.posSection).foregroundStyle(POS.posTextDanger)
                        Text("Python 脚本拥有你的用户权限，可读写文件、访问网络，实际访问范围可能超出声明。")
                    }
                    Text("插件声明需要访问" + HubLabels.text(item.package.permissions, HubLabels.permissions) + "。")
                    Text(item.isUpdate ? "更新会断开连接，需要重新授权。已采集的数据会保留。" :
                         "安装后仍需单独连接。确认授权后才会开始采集。").foregroundStyle(Color.hint)
                } else if item.isUpdate {
                    Text("更新将停止当前采集，已采集的数据会保留。重新授权文件夹后才会恢复。")
                    fileScope
                } else {
                    Text("请确认来源可信。安装后还需选择文件夹并授权。")
                    fileScope
                }
            }
        case .remove:
            Text("卸载后会断开连接并停止采集。已采集的数据会保留。")
        case .connect(_, let folder):
            Text("每分钟检查一次此文件夹，跳过隐藏文件和子文件夹。")
            Text(folder.path).textSelection(.enabled)
            fileScope
        case .disconnect:
            Text("将停止检查文件夹，已采集的数据会保留。")
            if let path = item.folder { Text(path).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var fileScope: some View {
        if !formats.isEmpty {
            Text("只读取授权文件夹里的 " + formats.map { "." + $0 }.joined(separator: "、") + " 文件。")
                .foregroundStyle(Color.hint)
        }
    }

    private var details: some View {
        let digest = change.useInstalled ? item.installedDigest ?? item.digest : item.digest
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            fact("插件标识", item.package.id)
            fact("版本", change.useInstalled ? item.installedVersion ?? item.package.version : item.marketVersion)
            if !digest.isEmpty { fact("校验值", digest) }
            fact("来源", origin)
            if !(change.useInstalled && item.updateAvailable) {
                fact("采集方式", HubLabels.text(item.package.collection, HubLabels.collection))
                fact("数据来源", item.dataSources)
                fact("声明权限", HubLabels.text(item.package.permissions, HubLabels.permissions))
            }
            if !formats.isEmpty { fact("文件格式", formats.joined(separator: "、")) }
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
            Text(label).foregroundStyle(Color.muted).frame(width: 68, alignment: .leading)
            Text(value).foregroundStyle(Color.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 15))
    }
}
