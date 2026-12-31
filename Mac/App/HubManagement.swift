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
            ScrollView { content() }.scrollIndicators(.hidden).frame(height: limit)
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
                if source.isDefault {
                    HubCodeLink(url: HubPublisherLinks.hub)
                } else {
                    Text(source.address).foregroundStyle(Color.hint).textSelection(.enabled)
                }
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

    var id: String { item.id }
    var destructive: Bool {
        switch self {
        case .remove, .disconnect: true
        default: false
        }
    }

    var action: String {
        switch self {
        case .install: item.isUpdate ? String(localized: "更新") : String(localized: "安装")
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

    private var item: HubEntry { change.item }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            HStack {
                Text(title).font(.posPage).accessibilityAddTraits(.isHeader)
                Spacer()
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }
            }
            HubSheetContent(limit: 400) {
                VStack(alignment: .leading, spacing: POS.posSpace16) {
                    scope
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Spacer()
                Button(String(localized: "取消")) { dismiss() }
                    .buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                if canConfirm {
                    Button(change.action, action: confirm)
                        .buttonStyle(POSChoice(primary: true, danger: change.destructive))
                }
            }
        }
        .font(.posReading).padding(POS.posSpace24).frame(width: HubLabels.chinese ? 466 : 540)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
    }

    private var canConfirm: Bool {
        if case .install = change { return item.canInstall }
        return true
    }

    private var title: String {
        let name = item.displayName
        return switch change {
        case .install: item.isUpdate ? String(localized: "更新插件") : String(localized: "安装插件")
        case .remove: String(localized: "卸载「\(name)」？")
        case .connect: String(localized: "允许「\(name)」读取文件？")
        case .disconnect: String(localized: "停止「\(name)」的采集？")
        }
    }

    @ViewBuilder private var scope: some View {
        if case .install = change {
            HStack(spacing: POS.posSpace12) {
                HubBadge(item: item, size: 42)
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    HStack(spacing: POS.posSpace8) {
                        Text(verbatim: item.displayName).font(.posSection)
                        if item.isOfficial { HubOfficialTag() }
                        else if item.isPersonalContribution { HubContributorTag() }
                    }
                    Text(verbatim: item.marketVersion).monospacedDigit().foregroundStyle(Color.hint)
                }
                Spacer(minLength: 0)
                if let links = item.publisher().links { HubCodeLink(url: links.code) }
            }
            if !item.isOfficial { HubSourceFacts(item: item, localURL: change.localURL) }
            if item.canInstall {
                Rule()
                HubAccessSummary(item: item, reviewing: true)
                notice
            } else {
                Text(item.reason.isEmpty ? String(localized: "此插件无法安装。") : item.displayReason)
                    .foregroundStyle(POS.posTextWarning)
            }
        } else {
            switch change {
            case .remove:
                Text(String(localized: "卸载后会断开连接并停止采集。已采集的数据会保留。"))
            case .connect(_, let folder):
                HubCollectionPreview(item: item)
                Text(verbatim: folder.path).textSelection(.enabled)
            case .disconnect:
                Text(String(localized: "将停止检查文件夹，已采集的数据会保留。"))
                if let path = item.folder { Text(verbatim: path).textSelection(.enabled) }
            case .install: EmptyView()
            }
            DisclosureGroup(String(localized: "权限与来源")) {
                HubSourceFacts(item: item, installed: true).padding(.top, POS.posSpace8)
            }.font(.posControl)
        }
    }

    @ViewBuilder private var notice: some View {
        if item.package.runtime?.type == "python-worker-v1" &&
           (item.isLocal || !item.source.isDefault || item.listing != nil) {
            Label(String(localized: "此插件会以你的用户权限运行 Python 脚本。"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(POS.posTextWarning)
        }
        if item.isUpdate {
            Text(String(localized: "更新后需重新授权，已有记录会保留。")).foregroundStyle(POS.posTextWarning)
        } else if item.snapshotProfile || item.folderProfile {
            Text(String(localized: "安装后需另行授权才会开始采集。")).foregroundStyle(Color.hint)
        }
    }
}
