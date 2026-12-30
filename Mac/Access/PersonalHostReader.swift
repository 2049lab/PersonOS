import SwiftUI

/// Read-only window on the shared archive. No remote rows enter the local timeline,
/// clipboard, widgets or local semantic index.
struct PersonalHostReader: View {
    @ObservedObject var personalHost: PersonalHostGateway
    let memory: Bool
    @State private var scope = "all"
    @State private var query = ""
    @State private var term = ""
    @State private var page = 0
    @State private var items = [LinkedItem]()
    @State private var selection: LinkedItem?
    @FocusState private var focused: Bool
    @State private var error = ""
    @State private var loading: (source: UUID, scope: String, term: String, page: Int)?
    @State private var operation: Task<Void, Never>?
    @State private var revision = UUID()
    private var updating: Bool { loading != nil }
    private var source: UUID? {
        personalHost.unlocked ? (personalHost.config.upstream?.id ?? personalHost.config.owner) : nil
    }
    private var scopes: [(String, String)] {
        if memory {
            return [
                ("thread", String(localized: "主线")),
                ("day", String(localized: "每日")),
                ("matter", String(localized: "事项")),
                ("person", String(localized: "人物")),
                ("goal", String(localized: "目标")),
                ("memory", String(localized: "手动记忆")),
            ]
        }
        return [
            ("all", String(localized: "全部原件")),
            ("session", String(localized: "AI 会话")),
            ("note", String(localized: "手记")),
            ("web", String(localized: "剪藏")),
            ("library", String(localized: "连接器")),
            ("knowledge", String(localized: "知识卡")),
        ]
    }
    private var title: String { personalHost.config.upstream?.name ?? personalHost.name }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Menu {
                    ForEach(scopes, id: \.0) { option in
                        Button(option.1) { scope = option.0; reload() }
                    }
                } label: { Text(scopes.first { $0.0 == scope }?.1 ?? String(localized: "原件")) }.frame(width: 129)
                Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
                TextField(String(localized: "搜索\(title)的资料"), text: $query).focused($focused).textFieldStyle(.plain).onSubmit { reload() }
                if updating { ProgressView().controlSize(.small) }
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新资料")) { reload(reset: false) }
                Rule().frame(width: 1, height: 18)
                Button { personalHost.presenting = true } label: {
                    Label(title, systemImage: "desktopcomputer").font(.posControl).lineLimit(1)
                }.buttonStyle(POSChoice())
                Button(String(localized: "本机资料")) { personalHost.remoteView = false }.buttonStyle(POSChoice())
            }.padding(.horizontal, 14).frame(height: 54).posPaper()
            HStack(spacing: 14) {
                list.frame(minWidth: 258, idealWidth: 310, maxWidth: 332)
                VStack(alignment: .leading, spacing: 0) {
                    article
                    if !error.isEmpty {
                        Text(error).font(.posControl).foregroundStyle(POS.posTextDanger).padding(16)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity).posPaper()
            }
        }
        .onChange(of: source, initial: true) { previous, origin in
            guard origin != nil else { clear(); return }
            if previous != nil && previous != origin { query = "" }
            if memory && scope == "all" { scope = "thread" }
            reload()
        }
        .onChange(of: personalHost.findFocus) { focused = true }
        .onDisappear { clear() }
    }

    private func heading(_ item: LinkedItem) -> String {
        if item.title.isEmpty, !item.source.isEmpty { return DesktopLabels.source(item.source) }
        return item.displayTitle
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(items) { item in
                        Button {
                            selection = item
                            error = ""
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(DesktopLabels.source(item.source)).lineLimit(1)
                                    Spacer()
                                    Text(Date(timeIntervalSince1970: item.created), format: .dateTime.month().day())
                                }.font(.posMeta).foregroundStyle(Color.hint)
                                Text(heading(item)).font(.posBody).lineLimit(2).multilineTextAlignment(.leading)
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selection?.id == item.id ? Color.lavender : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(8)
            }
            Rule()
            HStack {
                POSIconButton(symbol: "chevron.left", label: String(localized: "上一页")) { page -= 1; reload(reset: false) }
                    .disabled(page == 0 || updating)
                Spacer()
                let pageNumber = (page + 1).formatted()
                Text(String(localized: "第 \(pageNumber) 页 · \(items.count.formatted()) 条")).font(.posMeta).foregroundStyle(Color.hint)
                Spacer()
                POSIconButton(symbol: "chevron.right", label: String(localized: "下一页")) { page += 1; reload(reset: false) }
                    .disabled(items.count < 24 || updating)
            }.padding(12)
        }.posPaper()
    }

    private var article: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let item = selection {
                    Text(heading(item)).font(.posPage).fixedSize(horizontal: false, vertical: true)
                    let sourceName = DesktopLabels.source(item.source)
                    let timestamp = Date(timeIntervalSince1970: item.created).formatted()
                    Text(sourceName + "  ·  " + timestamp + "  ·  " + String(localized: "摘录"))
                        .font(.posControl).foregroundStyle(Color.hint)
                    Text(verbatim: item.text).font(.posBody).lineSpacing(5).textSelection(.enabled)
                } else if !updating {
                    Text(term.isEmpty ? String(localized: "暂无资料") : String(localized: "没有匹配的资料")).font(.posTitle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).id(selection?.id)
    }

    private func clear() {
        operation?.cancel()
        operation = nil
        revision = UUID()
        items = []
        selection = nil
        loading = nil
        error = ""
    }

    private func reload(reset: Bool = true) {
        guard let source else { clear(); return }
        if reset { term = query; page = 0 }
        let request = (source: source, scope: scope, term: term, page: page)
        if let loading, loading == request { return }
        clear()
        let id = revision
        loading = request
        operation = Task {
            guard revision == id, !Task.isCancelled else { return }
            defer { if revision == id { loading = nil; operation = nil } }
            guard self.source == request.source else { return }
            do {
                let reply = try await personalHost.request(.page(scope: request.scope, term: request.term,
                                                           offset: request.page * 24, limit: 24))
                guard revision == id else { return }
                items = reply.items ?? []
                selection = items.first
            } catch { if revision == id { self.error = error.localizedDescription } }
        }
    }
}
