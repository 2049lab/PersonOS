import SwiftUI

enum AttributionText {
    static let resource: Bundle = {
        if let resource = Bundle.main.url(forResource: "Attribution", withExtension: "bundle", subdirectory: "Kristal"),
           let bundle = Bundle(url: resource) { return bundle }
        return Bundle.main
    }()

    static func sourceName(_ source: String) -> String {
        switch source {
        case "手记": return AttributionText.value("手记")
        case "AI 会话": return AttributionText.value("AI 会话")
        default: return source
        }
    }

    static func value(_ key: String) -> String {
        resource.localizedString(forKey: key, value: key, table: "Attribution")
    }
}

private func labelText(_ key: String) -> String { AttributionText.value(key) }

struct AttributionChange: Encodable, Sendable {
    let operation: String
    let revision: String
    let ids: [String]
    let value: String?
}

struct AttributionPage: Decodable, Sendable {
    struct Evidence: Decodable, Identifiable, Sendable {
        let id, source, name, quote: String
        let at: Double
        let offset: Int
        let original, alias, project: String?
        let excluded: Bool?
    }

    struct Account: Decodable, Identifiable, Sendable {
        let id, parent, title: String
        let corrected: Bool
        let evidence: [Evidence]

        var reference: String { "Hi · " + String(id.prefix(8)) }
        var display: String { title + "  ·  " + reference }
    }

    let revision: String
    let canUndo: Bool
    let people: [Account]
    let labels: [String]
    var passages: [Evidence]
    var more: Bool

    var roots: [Account] { people.filter { $0.parent == $0.id } }

    func matches(_ query: String) -> [Account] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return roots }
        let ids = Set(people.filter { account in
            account.display.localizedStandardContains(term)
                || account.evidence.contains { ($0.alias ?? "").localizedStandardContains(term) }
        }.map(\.parent))
        return roots.filter { ids.contains($0.id) }
    }

    func appending(_ next: Self) throws -> Self {
        guard next.revision == revision, Set(passages.map(\.id)).isDisjoint(with: next.passages.map(\.id)) else {
            throw AttributionIssue.changed
        }
        var result = self
        result.passages += next.passages
        result.more = next.more
        return result
    }
}

enum AttributionIssue: Error { case changed, invalid }

/// The editor owns only a revision and the current visible evidence. The worker
/// checks both again, including for undo. No private state is stored in defaults.
@MainActor
struct AttributionReview<Original: View>: View {
    typealias Account = AttributionPage.Account
    typealias Evidence = AttributionPage.Evidence

    let request: (String, Int, AttributionChange?) async throws -> AttributionPage
    let original: (Evidence) -> Original
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var projects = false
    @State private var page: AttributionPage?
    @State private var account: String?
    @State private var peopleQuery = ""
    @State private var query = ""
    @State private var loadedQuery = ""
    @State private var selection = Set<String>()
    @State private var name = ""
    @State private var project = ""
    @State private var citation: Evidence?
    @State private var merge: Account?
    @State private var submitting = false
    @State private var issue = ""
    @State private var saved = false
    @State private var reload = 0
    @State private var generation = UUID()

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(labelText("核对人物与项目")).font(.title3.weight(.semibold))
                Spacer()
                Picker(labelText("核对范围"), selection: $projects) {
                    Text(labelText("人物")).tag(false)
                    Text(labelText("项目")).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 170)
                Spacer()
                Button(labelText("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            Group {
                if let page {
                    if projects { projectView(page) } else { peopleView(page) }
                } else if issue.isEmpty {
                    ProgressView().controlSize(.small)
                } else {
                    ContentUnavailableView(labelText("暂时无法核对"), systemImage: "arrow.clockwise")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 12) {
                if !issue.isEmpty {
                    Text(issue).foregroundStyle(.secondary)
                    Button(labelText("重新读取")) { refresh(); reload += 1 }
                } else if submitting {
                    ProgressView().controlSize(.small)
                } else {
                    Text(saved ? labelText("已保存到本机，原件保持不变。") : labelText("仅显示本机当前可读的证据。"))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(labelText("撤销上次修改"), systemImage: "arrow.uturn.backward") {
                    apply("undo")
                }.disabled(page?.canUndo != true || loadedQuery != term)
            }.font(.callout).padding(.horizontal, 18).frame(height: 50)
        }
        .frame(width: 810, height: 548)
        .disabled(submitting)
        .interactiveDismissDisabled(submitting)
        .sheet(item: $citation) { original($0) }
        .task(id: "\(reload)/\(term)") { await load() }
        .onChange(of: term) { selection.removeAll() }
        .onDisappear { generation = UUID() }
    }

    @ViewBuilder private func peopleView(_ page: AttributionPage) -> some View {
        let matches = page.matches(peopleQuery)
        let current = matches.first { $0.id == account } ?? matches.first
        if page.people.isEmpty {
            ContentUnavailableView(labelText("没有可核对的账号"), systemImage: "person.2",
                description: Text(labelText("只有双方都发过言的 Hi 私聊才会显示在这里。")))
        } else {
            HStack(spacing: 0) {
                VStack(spacing: 10) {
                    TextField(labelText("搜索姓名或别名"), text: $peopleQuery)
                        .textFieldStyle(.roundedBorder).padding(.horizontal, 12).padding(.top, 12)
                    List(matches, selection: Binding(get: { current?.id }, set: { account = $0 })) { person in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: person.title).fontWeight(.medium).lineLimit(1)
                            Text(verbatim: person.reference).font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).tag(person.id)
                    }.listStyle(.sidebar)
                }.frame(width: 226)
                Divider()
                if let current {
                    personDetail(current, page)
                        .onChange(of: current.id, initial: true) { name = current.title; merge = nil }
                        .onChange(of: current.title) { name = current.title }
                } else {
                    ContentUnavailableView.search(text: peopleQuery)
                }
            }
        }
    }

    private func personDetail(_ current: Account, _ page: AttributionPage) -> some View {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let partners = page.roots.filter { $0.id != current.id }.sorted {
            ($0.title != current.title ? 1 : 0, $0.title, $0.id) <
                ($1.title != current.title ? 1 : 0, $1.title, $1.id)
        }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                TextField(labelText("人物称呼"), text: $name).textFieldStyle(.roundedBorder)
                Button(labelText("保存称呼")) { apply("rename", [current.id], title) }
                    .disabled(title.isEmpty || title.count > 64 || title == current.title)
                if current.corrected {
                    Button(labelText("恢复原名")) { apply("reset", [current.id]) }
                }
                Menu(labelText("归并到…")) {
                    ForEach(partners) { partner in
                        Button(partner.display) { merge = partner }
                    }
                }.fixedSize().disabled(partners.isEmpty)
            }
            Text(labelText("核对账号和原话后再归并。每个账号都可以单独拆出。"))
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(page.people.filter { $0.parent == current.id }) { member in
                        Divider()
                        HStack {
                            Text(verbatim: member.reference).fontWeight(.semibold)
                            Spacer()
                            if member.id != current.id {
                                Button(labelText("拆分账号")) { apply("split", [member.id]) }
                            }
                        }
                        ForEach(member.evidence) { item in evidence(item) }
                    }
                }.padding(.trailing, 6)
            }
        }
        .padding(20)
        .alert(labelText("确认是同一个人？"), isPresented: Binding(
            get: { merge != nil }, set: { if !$0 { merge = nil } }), presenting: merge) { target in
                Button(labelText("取消"), role: .cancel) {}
                Button(labelText("归并账号")) {
                    account = target.id
                    apply("merge", [current.id], target.id)
                }
            } message: { target in
                Text(verbatim: current.display + "\n→ " + target.display + "\n\n" + labelText("一并移入已关联的账号。可撤销本次修改。"))
            }
    }

    private func evidence(_ item: Evidence) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if let alias = item.alias { Text(verbatim: alias).fontWeight(.medium) }
                if let assigned = item.project { Text(verbatim: assigned).fontWeight(.medium) }
                if item.excluded == true { Text(labelText("仅提及")).foregroundStyle(.secondary) }
                if item.alias == nil { Text(verbatim: AttributionText.sourceName(item.name)).foregroundStyle(.secondary) }
                Text(Date(timeIntervalSince1970: item.at), format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(labelText("查看原话")) { citation = item }.buttonStyle(.link)
            }
            Text(verbatim: item.quote).lineLimit(4).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func projectView(_ page: AttributionPage) -> some View {
        let title = project.trimmingCharacters(in: .whitespacesAndNewlines)
        let selected = selection.sorted()
        return VStack(alignment: .leading, spacing: 12) {
            Text(labelText("选中属于同一项目的原话，指定一个便于区分的名称。同名项目可分批指定不同名称。"))
                .font(.callout).foregroundStyle(.secondary)
            TextField(labelText("搜索项目名称或原话"), text: $query).textFieldStyle(.roundedBorder)
            if term != loadedQuery {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if page.passages.isEmpty {
                ContentUnavailableView(labelText("没有匹配的本人发言"), systemImage: "text.quote")
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(page.passages) { item in
                            HStack(alignment: .top, spacing: 12) {
                                Toggle(isOn: Binding(get: { selection.contains(item.id) }, set: { on in
                                    if on { selection.insert(item.id) } else { selection.remove(item.id) }
                                })) { Text(verbatim: item.quote) }
                                    .toggleStyle(.checkbox).labelsHidden()
                                    .disabled(selection.count >= 200 && !selection.contains(item.id))
                                evidence(item)
                            }
                            Divider()
                        }
                        if page.more {
                            Button(labelText("加载更多")) { nextPage(page) }
                        }
                    }.padding(.trailing, 8)
                }
            }
            HStack {
                Text(labelText("已选") + " " + String(selection.count)).foregroundStyle(.secondary)
                TextField(labelText("项目名称"), text: $project).textFieldStyle(.roundedBorder)
                if !page.labels.isEmpty {
                    Menu(labelText("已有项目")) {
                        ForEach(page.labels, id: \.self) { value in Button(value) { project = value } }
                    }.fixedSize()
                }
                Button(labelText("指定项目")) { apply("assign", selected, title) }
                    .buttonStyle(.borderedProminent).disabled(title.isEmpty || title.count > 64 || selected.isEmpty)
                Button(labelText("仅为提及")) { apply("exclude", selected) }
                    .help(labelText("从项目主线和推演中移除所选原话，保留原件。")).disabled(selected.isEmpty)
                Button(labelText("恢复自动归属")) { apply("automatic", selected) }.disabled(selected.isEmpty)
            }.disabled(loadedQuery != term)
        }.padding(18)
    }

    private func load() async {
        let id = UUID()
        generation = id
        let query = term
        issue = ""
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(200)) }
            let loaded = try await request(query, 0, nil)
            guard generation == id, !Task.isCancelled else { return }
            page = loaded
            loadedQuery = query
            selection.removeAll()
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            reject(error)
        }
    }

    private func apply(_ operation: String, _ ids: [String] = [], _ value: String? = nil) {
        guard let page, !submitting else { return }
        let change = AttributionChange(operation: operation, revision: page.revision, ids: ids, value: value)
        perform(0, change)
    }

    private func nextPage(_ previous: AttributionPage) { perform(previous.passages.count, nil) }

    private func perform(_ offset: Int, _ change: AttributionChange?) {
        guard let previous = page, !submitting else { return }
        let id = UUID()
        generation = id
        submitting = true
        issue = ""
        Task {
            defer { if generation == id { submitting = false } }
            do {
                let reply = try await request(term, offset, change)
                guard generation == id else { return }
                page = offset == 0 ? reply : try previous.appending(reply)
                loadedQuery = term
                if change != nil {
                    saved = true
                    selection.removeAll()
                }
            } catch {
                if generation == id { reject(error) }
            }
        }
    }

    private func reject(_ error: Error) {
        saved = false
        if let failure = error as? AttributionIssue, failure == .invalid {
            issue = labelText("无法应用修改，请核对名称和所选证据。")
        } else {
            page = nil
            citation = nil
            selection.removeAll()
            issue = labelText("资料已变化或暂时不可用，请重新读取。")
        }
    }
}
