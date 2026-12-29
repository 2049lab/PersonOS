import SwiftUI

/// Read-only window on the shared archive. No remote rows enter the local timeline,
/// question history, clipboard, widgets or local semantic index.
struct StudioReader: View {
    @ObservedObject var studio: StudioGateway
    let memory: Bool
    @State private var scope = "all"
    @State private var query = ""
    @State private var term = ""
    @State private var page = 0
    @State private var items = [LinkedItem]()
    @State private var selection: LinkedItem?
    @State private var models = [StudioModel]()
    @State private var model = ""
    @State private var question = ""
    @State private var include = false
    @State private var response = ""
    @State private var error = ""
    @State private var updating = false
    @State private var asking = false
    @State private var operation: Task<Void, Never>?
    @State private var revision = UUID()
    private var scopes: [(String, String)] {
        memory ? [("thread","主线"),("day","每日"),("matter","事项"),("person","人物"),("goal","目标"),("memory","手动记忆")]
            : [("all","全部原件"),("session","AI 会话"),("note","手记"),("web","剪藏"),("library","连接器"),("knowledge","知识卡")]
    }
    private var currentModel: StudioModel? { models.first { $0.id == model } }
    private var title: String { studio.config.upstream?.name ?? studio.name }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Menu {
                    ForEach(scopes, id: \.0) { option in
                        Button(option.1) { scope = option.0; reload() }
                    }
                } label: { Text(scopes.first { $0.0 == scope }?.1 ?? "原件") }.frame(width: 129)
                Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
                TextField("搜索\(title)的资料", text: $query).textFieldStyle(.plain).onSubmit { reload() }
                if updating { ProgressView().controlSize(.small) }
                POSIconButton(symbol: "arrow.clockwise", label: "刷新资料与模型") { reload(reset: false) }
                Rule().frame(width: 1, height: 18)
                Button { studio.presenting = true } label: {
                    Label(title, systemImage: "desktopcomputer").font(.posControl).lineLimit(1)
                }.buttonStyle(POSChoice())
                Button("本机资料") { studio.remoteView = false }.buttonStyle(POSChoice())
            }.padding(.horizontal, 14).frame(height: 54).posPaper()
            HStack(spacing: 14) {
                list.frame(minWidth: 258, idealWidth: 310, maxWidth: 332)
                VStack(alignment: .leading, spacing: 0) {
                    article
                    Rule()
                    composer
                }.frame(maxWidth: .infinity, maxHeight: .infinity).posPaper()
            }
        }.onAppear { scope = memory ? "thread" : "all"; reload() }
        .onDisappear { clear() }
        .onChange(of: studio.unlocked) { _, active in if !active { clear() } else { reload() } }
    }

    private var list: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(items) { item in
                        Button {
                            selection = item
                            include = false
                            response = ""
                            error = ""
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.source).lineLimit(1)
                                    Spacer()
                                    Text(Date(timeIntervalSince1970: item.created), format: .dateTime.month().day())
                                }.font(.posMeta).foregroundStyle(Color.hint)
                                Text(item.displayTitle).font(.posBody).lineLimit(2).multilineTextAlignment(.leading)
                            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selection?.id == item.id ? Color.lavender : .clear, in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(asking)
                    }
                }.padding(8)
            }
            Rule()
            HStack {
                POSIconButton(symbol: "chevron.left", label: "上一页") { page -= 1; reload(reset: false) }
                    .disabled(page == 0 || updating)
                Spacer()
                Text("第 \(page + 1) 页 · \(items.count) 条").font(.posMeta).foregroundStyle(Color.hint)
                Spacer()
                POSIconButton(symbol: "chevron.right", label: "下一页") { page += 1; reload(reset: false) }
                    .disabled(items.count < 24 || updating)
            }.padding(12)
        }.posPaper()
    }

    private var article: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let item = selection {
                    Text(item.displayTitle).font(.posPage).fixedSize(horizontal: false, vertical: true)
                    Text(item.source + "  ·  " + Date(timeIntervalSince1970: item.created).formatted() + "  ·  摘录")
                        .font(.posControl).foregroundStyle(Color.hint)
                    Text(verbatim: item.text).font(.posBody).lineSpacing(5).textSelection(.enabled)
                } else if !updating {
                    Text(term.isEmpty ? "暂无资料" : "没有匹配的资料").font(.posTitle)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).id(selection?.studioReference)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !response.isEmpty {
                ScrollView {
                    Text(verbatim: response).font(.posBody).lineSpacing(4).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
            }
            if !error.isEmpty { Text(error).font(.posControl).foregroundStyle(POS.posTextWarning) }
            HStack(spacing: 12) {
                Menu {
                    ForEach(models) { item in
                        Button(item.computer + " · " + item.name) { model = item.id; include = false; response = "" }
                    }
                } label: {
                    Text(currentModel.map { $0.computer + " · " + $0.name } ?? (models.isEmpty ? "暂无共享模型" : "选择模型"))
                        .lineLimit(1)
                }.frame(maxWidth: 254).disabled(models.isEmpty || asking)
                Spacer()
                Toggle("附上当前摘录", isOn: $include).toggleStyle(.checkbox).font(.posControl)
                    .disabled(selection == nil || asking)
            }
            HStack {
                TextField("向所选设备上的模型提问", text: $question, axis: .vertical)
                    .lineLimit(1...4).textFieldStyle(.plain).disabled(asking)
                if asking {
                    ProgressView().controlSize(.small)
                    Button("停止等待") { operation?.cancel(); asking = false }.buttonStyle(POSChoice())
                } else {
                    Button("发送") { ask() }.buttonStyle(POSChoice(primary: true))
                        .disabled(currentModel == nil || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || updating)
                }
            }.padding(10).background(Color.soft, in: RoundedRectangle(cornerRadius: 12))
        }.padding(18)
    }

    private func clear() {
        operation?.cancel()
        revision = UUID()
        items = []
        selection = nil
        include = false
        asking = false
        updating = false
        response = ""
        error = ""
    }

    private func reload(reset: Bool = true) {
        clear()
        if reset { term = query; page = 0 }
        let id = revision
        updating = true
        operation = Task {
            defer { if revision == id { updating = false } }
            do {
                let available = try await studio.request(.status).models ?? []
                guard revision == id else { return }
                models = available
                if model.isEmpty && models.count == 1 { model = models[0].id }
                let reply = try await studio.request(.page(scope: scope, term: term, offset: page * 24, limit: 24))
                guard revision == id else { return }
                items = reply.items ?? []
                selection = items.first
            } catch { if revision == id { self.error = error.localizedDescription } }
        }
    }

    private func ask() {
        let id = UUID()
        revision = id
        asking = true
        error = ""
        response = ""
        let refs = include ? selection.map { [$0.studioReference] } ?? [] : []
        let call = StudioCall.ask(model: model, question: question, scope: scope,
                                  term: term, offset: page * 24, references: refs)
        operation = Task {
            defer { if revision == id { asking = false } }
            do {
                let reply = try await studio.request(call)
                guard revision == id else { return }
                response = reply.answer ?? ""
            } catch { if revision == id && !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
