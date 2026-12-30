import SwiftUI

/// This sheet owns its own navigation so the local library stays on the same item.
struct PersonCloudView: View {
    @ObservedObject var cloud: PersonCloud
    var draft: CloudDraft? = nil
    var embedded = false
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var reading: String?
    @State private var approval: CloudReadRequest?
    @State private var composing: CloudDraft?
    @State private var access = false
    @State private var removing: CloudSubmission?
    @State private var refreshing = false

    var body: some View {
        Group {
            if let draft, cloud.signedIn {
                CloudComposer(cloud: cloud, original: draft)
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    if !cloud.signedIn { CloudLoginView(cloud: cloud) }
                    else if access { CloudAccessView(cloud: cloud) }
                    else if let reading {
                        if let row = cloud.record(reading) {
                            ScrollView { CloudRecordBody(row: row).padding(22) }
                        } else { ContentUnavailableView(String(localized: "资料已不可用"), systemImage: "doc") }
                    } else { library }
                }
            }
        }
        .sheet(item: $composing) { row in
            CloudComposer(cloud: cloud, original: row, saved: cloud.drafts.first { $0.id == row.id })
                .cloudSheetSize()
        }
        .sheet(item: $approval) { request in
            CloudApprovalView(cloud: cloud, request: request).id(request.id).cloudSheetSize()
        }
        .alert(String(localized: "删除本机草稿？"), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { item in
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "删除"), role: .destructive) { cloud.discard(item) }
        } message: { item in Text(verbatim: item.draft.title) }
        .onChange(of: cloud.signedIn) { _, connected in
            if !connected {
                search = ""; access = false; reading = nil; approval = nil; composing = nil; removing = nil
            }
        }
        .interactiveDismissDisabled(cloud.busy)
        #if os(macOS)
        .tint(Color(red: 0.33, green: 0.27, blue: 0.64))
        #endif
    }

    private var header: some View {
        HStack(spacing: 14) {
            if access || reading != nil {
                Button { access = false; reading = nil } label: { Label(String(localized: "返回"), systemImage: "chevron.left") }
                    .labelStyle(.iconOnly)
            }
            Text(access ? String(localized: "访问管理") : String(localized: "自建资料库")).font(.headline)
            Spacer()
            if cloud.busy || refreshing { ProgressView().controlSize(.small) }
            if cloud.signedIn {
                Button {
                    refreshing = true
                    Task {
                        defer { refreshing = false }
                        await cloud.refresh(full: true)
                        if access { await cloud.loadAccess() }
                    }
                } label: { Label(String(localized: "刷新"), systemImage: "arrow.clockwise") }.labelStyle(.iconOnly).disabled(refreshing)
                if !access && reading == nil {
                    Button { access = true } label: {
                        Label(String(localized: "访问管理"), systemImage: "person.crop.circle")
                    }.labelStyle(.iconOnly)
                }
            }
            if !embedded { Button(String(localized: "完成")) { dismiss() } }
        }.buttonStyle(.plain).disabled(cloud.busy).padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var matches: [CloudRecord] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return cloud.records }
        return cloud.records.filter { row in
            if let path = ContextTags.filter(q) { return ContextTags.matches(path, in: row.title + "\n" + row.body) }
            return row.title.localizedStandardContains(q) || row.body.localizedStandardContains(q)
            || row.source.localizedStandardContains(q)
            || row.fields.contains { $0.label.localizedStandardContains(q) || $0.value.localizedStandardContains(q) }
        }
    }

    private var library: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(String(localized: "搜索资料或 #标签"), text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Label(String(localized: "清除"), systemImage: "xmark.circle.fill") }
                        .foregroundStyle(.secondary).labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }.padding(.horizontal, 20).padding(.vertical, 12)
            CloudTagBar(text: $search, paths: cloud.paths, searching: true)
                .padding(.horizontal, 20)
            List {
                HStack {
                    Text(cloud.syncStatus).font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                    if cloud.connectionIssue != nil {
                        Button(String(localized: "重试")) { Task { await cloud.refresh(full: true) } }
                    }
                }
                if let error = cloud.errorMessage {
                    Text(verbatim: error).foregroundStyle(.secondary).font(.subheadline)
                }
                if !cloud.requests.isEmpty {
                    Section(String(localized: "待处理")) {
                        ForEach(cloud.requests) { request in
                            Button { approval = request } label: {
                                HStack {
                                    Image(systemName: "checkmark.shield")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: request.caller).font(.headline)
                                        Text(verbatim: request.purpose).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !cloud.drafts.isEmpty {
                    Section(String(localized: "本机草稿 · 不自动上传")) {
                        ForEach(cloud.drafts) { item in
                            HStack(spacing: 12) {
                                Button { composing = item.draft } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(verbatim: item.draft.title).lineLimit(2)
                                        Text("\(item.saved.formatted()) · \(cloudLevel(item.level))")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button(role: .destructive) { removing = item } label: {
                                    Label(String(localized: "删除草稿"), systemImage: "trash")
                                }.buttonStyle(.borderless).labelStyle(.iconOnly)
                            }
                        }
                    }
                }
                Section(String(localized: "资料")) {
                    let rows = matches
                    if !cloud.loaded && cloud.connectionIssue == nil { ProgressView().controlSize(.small) }
                    else if rows.isEmpty && cloud.loaded {
                        Text(search.isEmpty ? String(localized: "还没有云端资料") : String(localized: "没有匹配的资料")).foregroundStyle(.secondary)
                    }
                    ForEach(rows) { row in
                        Button { reading = row.id } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: row.title).font(.headline).lineLimit(2)
                                if row.level < 2 && !row.body.isEmpty {
                                    Text(verbatim: row.body).lineLimit(2).foregroundStyle(.secondary)
                                }
                                Text("\(row.source) · \(cloudTime(row.createdAt)) · \(cloudLevel(row.level))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }.refreshable { await cloud.refresh(full: true) }
            Divider()
            HStack {
                Button { access = true } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: cloud.username).lineLimit(1)
                        Text(String(localized: "访问管理")).font(.caption).foregroundStyle(.secondary)
                    }
                }.buttonStyle(.plain)
                Spacer()
                Button {
                    composing = CloudDraft(title: "", text: "", source: "PersonOS")
                } label: {
                    Label(String(localized: "新建"), systemImage: "square.and.pencil")
                }.buttonStyle(.borderedProminent)
            }.padding(.horizontal, 20).padding(.vertical, 14)
        }
    }
}

private struct CloudLoginView: View {
    @ObservedObject var cloud: PersonCloud
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var register = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "icloud").font(.largeTitle).foregroundStyle(.tint)
                Text(String(localized: "跨设备使用资料")).font(.title2.weight(.semibold))
                Text(String(localized: "登录后可在 Mac 和 iPhone 查看云端资料并审批读取申请。此设备的本地资料不会自动上传。"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Picker(String(localized: "账号"), selection: $register) {
                    Text(String(localized: "登录")).tag(false)
                    Text(String(localized: "注册")).tag(true)
                }.pickerStyle(.segmented).labelsHidden()
                VStack(alignment: .leading, spacing: 7) {
                    Text(String(localized: "服务地址")).font(.subheadline)
                    TextField("https://", text: $address)
                        #if os(iOS)
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                    Text(String(localized: "请仅使用受信任的服务。托管服务可处理你保存的明文。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                TextField(String(localized: "账号"), text: $username)
                    .textContentType(.username)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    .autocorrectionDisabled()
                SecureField(register ? String(localized: "密码，至少 12 个字符") : String(localized: "密码"), text: $password)
                    .textContentType(register ? .newPassword : .password)
                if let message = cloud.errorMessage {
                    Text(verbatim: message).font(.subheadline).foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        await cloud.login(server: address, username: username, password: password, register: register)
                        password = ""
                    }
                } label: {
                    Text(register ? String(localized: "创建云端账号") : String(localized: "登录云端")).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).disabled(address.isEmpty || username.isEmpty || password.isEmpty)
            }.frame(maxWidth: 408).padding(24).frame(maxWidth: .infinity)
                .textFieldStyle(.roundedBorder).controlSize(.large).disabled(cloud.busy)
        }.onDisappear { password = "" }
    }
}

private struct CloudComposer: View {
    @ObservedObject var cloud: PersonCloud
    @Environment(\.dismiss) private var dismiss
    @State private var row: CloudDraft
    @State private var category = "document"
    @State private var level = -1
    @State private var confirm = false

    @State private var localIssue: String?
    @State private var prior: CloudSubmission?
    @State private var discardChanges = false
    @State private var initial: CloudDraft

    private var dirty: Bool {
        initial != row || (prior?.category ?? "document") != category || (prior?.level ?? -1) != level
    }

    init(cloud: PersonCloud, original: CloudDraft, saved: CloudSubmission? = nil) {
        self.cloud = cloud
        _row = State(initialValue: original)
        _initial = State(initialValue: original)
        _prior = State(initialValue: saved)
        _category = State(initialValue: saved?.category ?? "document")
        _level = State(initialValue: saved?.level ?? -1)
    }

    private var incomplete: Bool {
        issue != nil || level < 0 || [row.title, row.source, row.text]
            .contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private var issue: String? {
        if row.title.unicodeScalars.count > 200 || row.source.unicodeScalars.count > 200 {
            return String(localized: "标题和来源分别限 200 字。")
        }
        if row.text.unicodeScalars.count > 100_000 { return String(localized: "正文超过 10 万字，请缩短后再上传。") }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(String(localized: "取消")) {
                    if dirty { discardChanges = true }
                    else { dismiss() }
                }
                Spacer()
                Text(String(localized: "保存到云端")).font(.headline)
                Spacer()
                Button(String(localized: "上传")) { confirm = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(incomplete || !cloud.loaded || cloud.connectionIssue != nil)
            }
            Text("\(cloud.username) · \(cloud.server)").font(.caption).foregroundStyle(.secondary)
            TextField(String(localized: "标题"), text: $row.title).font(.headline)
            TextField(String(localized: "来源"), text: $row.source)
            TextEditor(text: $row.text).font(.body).lineSpacing(4).frame(minHeight: 110)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            CloudTagBar(text: $row.text, paths: cloud.paths)
            Picker(String(localized: "分类"), selection: $category) {
                Text(String(localized: "文档")).tag("document")
                Text(String(localized: "记忆")).tag("memory")
                Text(String(localized: "身份")).tag("identity")
                Text(String(localized: "待办")).tag("todo")
            }.pickerStyle(.segmented)
            Picker(String(localized: "密级"), selection: $level) {
                Text(String(localized: "请选择")).tag(-1)
                ForEach(0...3, id: \.self) { value in Text(cloudLevel(value)).tag(value) }
            }
            HStack {
                Button(String(localized: "存为本机草稿")) {
                    do {
                        try cloud.keep(row, category: category, level: level, replacing: prior)
                        dismiss()
                    } catch { localIssue = CloudFailure.describe(error) }
                }.disabled(incomplete)
                Text(String(localized: "加密保存在此设备，不自动上传。")).font(.caption).foregroundStyle(.secondary)
                if cloud.connectionIssue != nil {
                    Button(String(localized: "重试")) { Task { await cloud.refresh(full: true) } }
                }
            }
            if let issue = issue ?? localIssue ?? cloud.errorMessage {
                Text(verbatim: issue).font(.footnote).foregroundStyle(.secondary)
            }
            if cloud.conflictingDraft == row.id || localIssue != nil {
                Button(String(localized: "另存为新的本机草稿")) {
                    do {
                        let copy = CloudDraft(title: row.title, text: row.text, source: row.source)
                        try cloud.keep(copy, category: category, level: level)
                        dismiss()
                    } catch { localIssue = CloudFailure.describe(error) }
                }.disabled(incomplete)
            }
        }
        .padding(20).disabled(cloud.busy)
        .interactiveDismissDisabled(cloud.busy || dirty)
        .alert(String(localized: "放弃本次编辑？"), isPresented: $discardChanges) {
            Button(String(localized: "放弃"), role: .destructive) { dismiss() }
            Button(String(localized: "继续编辑"), role: .cancel) {}
        }
        .confirmationDialog(String(localized: "保存到 \(cloud.username) 的云空间？"), isPresented: $confirm, titleVisibility: .visible) {
            Button(String(localized: "确认上传")) {
                Task { if await cloud.save(row, category: category, level: level, replacing: prior) { dismiss() } }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(String(localized: "仅发送本页的文字与分类信息。托管服务可以处理明文，已生效的会话授权可能涵盖新增资料。若上次上传中断，请先确认云端是否已有副本。"))
        }
    }
}

private extension View {
    @ViewBuilder func cloudSheetSize() -> some View {
        #if os(macOS)
        self.frame(width: 510, height: 500)
        #else
        self
        #endif
    }
}

/// Build suggestions within the selected space only, including each ancestor.
enum CloudTagIndex {
    static func collect(_ texts: [String]) -> [String] {
        let paths = texts.flatMap { ContextTags.paths(in: $0) }.flatMap(ContextTags.lineage)
        return ContextTags.suggestions(for: "", paths: paths.sorted())
    }
}

struct CloudTagBar: View {
    @Binding var text: String
    let paths: [String]
    var searching = false

    var body: some View {
        if let fragment = ContextTags.fragment(in: text) {
            let suggestions = ContextTags.suggestions(for: fragment, paths: paths).prefix(12)
            if !suggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(suggestions, id: \.self) { path in
                            Button {
                                text = String(text.dropLast(fragment.count)) + path + (searching ? "" : " ")
                            } label: { Text(verbatim: "#" + path) }
                            .buttonStyle(.bordered).controlSize(.small)
                        }
                    }.padding(.bottom, 6)
                }
            } else if !searching {
                Text(String(localized: "用 / 添加子标签，例如 #读书/小说")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
