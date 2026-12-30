import SwiftUI

struct DirectoryPerson: Codable, Identifiable, Sendable {
    let id: String
    let title: String
    let department: String
    let contact: String
    var descendant: Bool?
}

extension SourceDirectory {
    func followedPeople() throws -> [DirectoryPerson] {
        let pin = try account()
        guard source == .redoc else { return [] }
        let db = try SQL(database(pin), readOnly: true)
        let rows = try db.run("""
            SELECT o.id,o.title,o.department,o.contact FROM owners o
            JOIN preferences p USING(id) WHERE p.listed AND p.mode!='excluded' ORDER BY o.title
            """)
        guard try account() == pin else { throw LocalFailure(String(localized: "账号已切换，请重新打开。")) }
        return rows.map { DirectoryPerson(id: $0["id"], title: $0["title"],
                                      department: $0["department"], contact: $0["contact"]) }
    }

    func follow(_ people: [DirectoryPerson], enabled: Bool, pin: String) throws {
        guard source == .redoc, people.allSatisfy({ $0.id.hasPrefix("owner:") }), try account() == pin else {
            throw LocalFailure(String(localized: "账号已切换，请重新打开。"))
        }
        let db = try SQL(database(pin))
        try db.write {
            guard try account() == pin else { throw LocalFailure(String(localized: "账号已切换，请重新打开。")) }
            for person in people {
                if enabled {
                    try db.run("""
                        INSERT INTO owners(id,title,contact,department) VALUES(?,?,?,?)
                        ON CONFLICT(id) DO UPDATE SET title=excluded.title,contact=excluded.contact,
                            department=excluded.department
                        """, [person.id, person.title, person.contact, person.department])
                    try db.run("""
                        INSERT INTO preferences(id) VALUES(?)
                        ON CONFLICT(id) DO UPDATE SET mode='normal',listed=1
                        """, [person.id])
                } else {
                    try db.run("UPDATE preferences SET mode='excluded' WHERE id=?", [person.id])
                }
            }
        }
    }
}

struct FollowPeopleView: View {
    @ObservedObject var connector: LibraryConnector
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var pin = ""
    @State private var followed = [DirectoryPerson]()
    @State private var results = LibraryConnector.Report()
    @State private var peers: LibraryConnector.Report?
    @State private var includeChildren = false
    @State private var confirmBatch = false
    @State private var showFollowing = false
    @State private var submitted = ""
    @State private var loading = false
    @State private var saving = false
    @State private var issue = ""
    private let directory = SourceDirectory(source: .redoc)
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var following: Set<String> { Set(followed.map(\.id)) }
    private var candidates: [DirectoryPerson] {
        let ids = following
        return (results.people ?? []).filter {
            !submitted.isEmpty || (!ids.contains($0.id) && (includeChildren || $0.descendant != true))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(String(localized: "关注的人")).font(.posPage)
                Spacer()
                POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(String(localized: "同步对方拥有且你能读取的文档，包括他人转交的文档。与已选空间合并去重。取消关注保留本机记录。"))
                .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: POS.posSpace8) {
                TextField(String(localized: "姓名、昵称或邮箱"), text: $query)
                    .textFieldStyle(.roundedBorder).onSubmit { search() }
                Button(String(localized: "搜索")) { search() }.buttonStyle(POSChoice()).disabled(term.isEmpty)
            }.disabled(loading || saving)
            if !issue.isEmpty { Text(issue).foregroundStyle(POS.posTextWarning) }
            if submitted.isEmpty {
                department
            }
            if !showFollowing && results.partialList == true {
                Text(String(localized: "仅列出部分搜索结果，批量关注只处理下方候选。"))
                    .font(.posMeta).foregroundStyle(POS.posTextWarning)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if showFollowing {
                        if followed.isEmpty { Text(String(localized: "还没有关注同事")).foregroundStyle(Color.hint) }
                        ForEach(followed) { row($0, on: true) }
                    } else if loading {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    } else {
                        let ids = following
                        if candidates.isEmpty && issue.isEmpty {
                            Text(submitted.isEmpty ? String(localized: "暂无其他同部门候选，可直接搜索同事。") : String(localized: "未找到匹配的同事"))
                                .foregroundStyle(Color.hint).padding(.vertical, POS.posSpace12)
                        }
                        ForEach(candidates) { row($0, on: ids.contains($0.id)) }
                    }
                }
            }.id(submitted + String(includeChildren) + String(showFollowing))
            if !submitted.isEmpty {
                Button(String(localized: "返回同部门")) { query = ""; search() }
                    .buttonStyle(POSChoice()).disabled(loading || saving)
            }
        }
        .font(.posControl).padding(POS.posSpace24).frame(width: 520, height: 560)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
        .task {
            do {
                pin = try directory.account()
                followed = try directory.followedPeople()
                search()
            } catch { issue = String(localized: "暂时无法读取关注列表，请同步后重试。") }
        }
    }

    private var department: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if !showFollowing, let organization = results.organization {
                Text(organization).font(.posMeta).foregroundStyle(Color.hint)
                    .lineLimit(2).truncationMode(.middle).help(organization)
            }
            HStack {
                POSSegments(labels: [String(localized: "同部门"), String(localized: "已关注")], selected: showFollowing ? 1 : 0, width: 76) {
                    showFollowing = $0 == 1
                }
                if !showFollowing && (results.people ?? []).contains(where: { $0.descendant == true }) {
                    Toggle(String(localized: "包含下级部门"), isOn: $includeChildren).toggleStyle(.checkbox).disabled(saving)
                }
                Spacer()
                if !showFollowing { bulkButton }
            }
        }
    }

    private var bulkButton: some View {
        Button(String(localized: "一键关注")) { confirmBatch = true }
            .buttonStyle(POSChoice()).disabled(saving || loading || candidates.isEmpty || !term.isEmpty)
            .alert(String(localized: "关注这 \(candidates.count.formatted()) 位同事？"), isPresented: $confirmBatch) {
                Button(String(localized: "取消"), role: .cancel) {}
                Button(String(localized: "确认关注")) { change(candidates, enabled: true) }
            } message: {
                Text(String(localized: "仅关注当前列出的同事，分批同步他们拥有且你能读取的普通文档。人员变动后不会自动增减关注。"))
            }
    }

    private func row(_ person: DirectoryPerson, on: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: POS.posSpace12) {
                Text(person.title).lineLimit(1)
                Text(person.department).font(.posMeta).foregroundStyle(Color.hint).lineLimit(1)
                Spacer()
                Button(on ? String(localized: "取消关注") : String(localized: "关注")) { change([person], enabled: !on) }
                    .buttonStyle(POSChoice()).disabled(saving || loading)
            }.frame(minHeight: 48)
            Rule()
        }
    }

    private func search() {
        guard !loading && !saving && !pin.isEmpty else { return }
        showFollowing = false
        submitted = term
        issue = ""
        if submitted.isEmpty, let peers { results = peers; return }
        results = LibraryConnector.Report()
        loading = true
        Task {
            defer { loading = false }
            do {
                results = try await connector.findPeople(submitted, pin: pin)
                if submitted.isEmpty { peers = results }
            } catch { issue = (error as? LocalFailure)?.message ?? String(localized: "查询失败，请重试。") }
        }
    }

    private func change(_ people: [DirectoryPerson], enabled: Bool) {
        guard !saving else { return }
        saving = true
        issue = ""
        Task { [pin, directory] in
            defer { saving = false }
            do {
                followed = try await Task.detached {
                    try directory.follow(people, enabled: enabled, pin: pin)
                    return try directory.followedPeople()
                }.value
                if enabled {
                    if people.count > 1 { showFollowing = true }
                    connector.schedule(refresh: true)
                }
            } catch { issue = (error as? LocalFailure)?.message ?? String(localized: "保存失败，请重试。") }
        }
    }
}
