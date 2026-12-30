import SwiftUI
import UniformTypeIdentifiers

struct PersonAppleSyncView: View {
    @ObservedObject var sync: PersonAppleSync
    var draft: CloudDraft? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var editing: AppleNote?
    @State private var new = false
    @State private var reviewing: AppleConflict?
    @State private var disable = false
    @State private var choosing = false
    @State private var pickerIssue: String?
    @State private var cancelling: AppleEdit?
    @State private var cancelIssue: String?

    private var filtered: [AppleNote] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return sync.records }
        if let tag = ContextTags.filter(q) {
            return sync.records.filter { ContextTags.matches(tag, in: $0.title + "\n" + $0.text) }
        }
        return sync.records.filter {
            $0.title.localizedStandardContains(q) || $0.text.localizedStandardContains(q)
                || $0.source.localizedStandardContains(q)
        }
    }

    var body: some View {
        Group {
            if let draft, sync.ready {
                AppleNoteEditor(sync: sync, draft: draft)
            } else {
                VStack(spacing: 0) {
                    header
                    Divider()
                    if !sync.enabled { setup }
                    else {
                        if let issue = sync.issue {
                            HStack {
                                Text(verbatim: issue).font(.subheadline).foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button(String(localized: "重试")) { sync.refresh() }.disabled(sync.busy)
                            }.padding(16)
                        }
                        if sync.ready { library }
                        else { ContentUnavailableView(String(localized: "等待 iCloud"), systemImage: "icloud") }
                    }
                }
            }
        }
        .sheet(item: $editing) { row in
            AppleNoteEditor(sync: sync, original: row).appleSheetSize()
        }
        .sheet(isPresented: $new) {
            AppleNoteEditor(sync: sync).appleSheetSize()
        }
        .sheet(item: $reviewing) { item in
            AppleConflictReview(sync: sync, item: item).appleSheetSize()
        }
        .onChange(of: sync.ready) { _, ready in
            if !ready {
                editing = nil; reviewing = nil; new = false; search = ""
                cancelling = nil; cancelIssue = nil
            }
        }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                pickerIssue = nil
                sync.readFolder(selected: url)
            case .failure:
                pickerIssue = String(localized: "无法打开所选目录，请重新选择。")
            }
        }
        .alert(String(localized: "撤回本机待同步改动？"), isPresented: Binding(
            get: { cancelling != nil }, set: { if !$0 { cancelling = nil } }
        ), presenting: cancelling) { edit in
            Button(String(localized: "撤回"), role: .destructive) {
                do { try sync.cancel(edit); cancelIssue = nil }
                catch { cancelIssue = error.localizedDescription }
            }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { edit in
            let title = sync.queuedTitle(edit)
            Text(String(localized: "将放弃「\(title)」的本机修改。iCloud 如果已收到改动，仍会在下次同步时返回。"))
        }
        .alert(sync.usingFolder ? String(localized: "断开此文件夹？") : String(localized: "暂停此设备的 iCloud 同步？"), isPresented: $disable) {
            Button(sync.usingFolder ? String(localized: "断开") : String(localized: "暂停同步"), role: .destructive) { sync.disable() }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: {
            Text(sync.usingFolder ? String(localized: "移除此设备保存的文件夹授权，保留文件夹里的所有文件。") :
                 String(localized: "保留 iCloud 中的资料和此设备的加密缓存。下次为相同账号开启时将继续提交待同步改动。"))
        }
        #if os(macOS)
        .tint(Color(red: 0.33, green: 0.27, blue: 0.64))
        #endif
    }

    private var header: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(String(localized: "iCloud 同步")).font(.headline)
                if sync.enabled { Text(sync.status).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if sync.busy { ProgressView().controlSize(.small) }
            if sync.enabled {
                Button { sync.refresh() } label: { Label(String(localized: "立即同步"), systemImage: "arrow.clockwise") }
                    .labelStyle(.iconOnly).disabled(sync.busy)
                Menu {
                    Button(sync.usingFolder ? String(localized: "断开文件夹") : String(localized: "暂停同步"), role: .destructive) { disable = true }
                } label: { Label(String(localized: "更多"), systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
            }
            Button(String(localized: "完成")) { dismiss() }
        }.buttonStyle(.plain).padding(18)
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Image(systemName: "icloud").font(.largeTitle).foregroundStyle(.tint)
                Text(String(localized: "在自己的设备间同步")).font(.title2.weight(.semibold))
                Text(String(localized: "只加入你选中的文字。这里的资料不会自动进入 PersonOS 云或提供给 AI。"))
                if let problem = pickerIssue ?? sync.issue {
                    Text(verbatim: problem).font(.subheadline).foregroundStyle(.secondary)
                }
                Divider()
                Text(String(localized: "iCloud 云盘文件夹")).font(.headline)
                Text(String(localized: "在 Mac 和 iPhone 上选择 iCloud 云盘里的同一个私人文件夹。若选择本地目录，文件只保存在此设备。"))
                    .foregroundStyle(.secondary)
                Label(String(localized: "文字按明文 JSON 保存。能访问该文件夹的人和应用都可以阅读。"), systemImage: "lock.open")
                    .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "选择文件夹")) { choosing = true }
                    .buttonStyle(.borderedProminent).controlSize(.large).disabled(sync.busy)
                if sync.available {
                    Divider()
                    Text(String(localized: "iCloud 私有数据库")).font(.headline)
                    Text(String(localized: "使用 CloudKit 加密字段，在相同 Apple 账号的设备间同步更改和删除。重新开启后会继续提交待同步改动。"))
                        .foregroundStyle(.secondary)
                    Button(String(localized: "开启私有数据库同步")) { sync.enable() }
                        .buttonStyle(.bordered).controlSize(.large).disabled(sync.busy)
                }
            }.lineSpacing(4).frame(maxWidth: 420, alignment: .leading).padding(26).frame(maxWidth: .infinity)
        }
    }

    private var library: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(String(localized: "搜索资料或 #标签"), text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button { search = "" } label: { Label(String(localized: "清除"), systemImage: "xmark.circle.fill") }
                        .labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain)
                }
            }.padding(.horizontal, 18).padding(.vertical, 12)
            CloudTagBar(text: $search, paths: sync.paths, searching: true).padding(.horizontal, 18)
            List {
                if let time = sync.lastSync, sync.usingFolder || sync.pending > 0 || sync.issue != nil {
                    let timestamp = time.formatted()
                    Text(sync.usingFolder
                         ? String(localized: "上次读取文件夹 \(timestamp)。跨设备进度请在文件提供方查看。")
                         : String(localized: "上次同步 \(timestamp)"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let cancelIssue {
                    Text(verbatim: cancelIssue).foregroundStyle(.secondary)
                }
                if !sync.conflicts.isEmpty {
                    Section(String(localized: "两端均有改动")) {
                        ForEach(sync.conflicts) { item in
                            Button { reviewing = item } label: {
                                Label(item.edit.next.note?.title ?? item.other?.note?.title ?? String(localized: "查看冲突"),
                                      systemImage: "arrow.triangle.branch")
                            }
                        }
                    }
                }
                if !sync.pendingItems.isEmpty {
                    Section(String(localized: "待同步 · 将自动重试")) {
                        ForEach(sync.pendingItems) { edit in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: sync.queuedTitle(edit)).lineLimit(1)
                                    Text(edit.next.note == nil ? String(localized: "删除") : (edit.base == nil ? String(localized: "新增") : String(localized: "修改")))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(String(localized: "撤回"), role: .destructive) { cancelling = edit }
                                    .buttonStyle(.borderless).disabled(sync.busy)
                            }
                        }
                    }
                }
                Section(sync.usingFolder ? String(localized: "文件夹资料") : String(localized: "同步资料")) {
                    let rows = filtered
                    if rows.isEmpty {
                        Text(search.isEmpty ? String(localized: "尚未加入资料") : String(localized: "没有匹配的资料")).foregroundStyle(.secondary)
                    }
                    ForEach(rows) { note in
                        Button {
                            if let conflict = sync.conflicts.first(where: { $0.id == note.id }) {
                                reviewing = conflict
                            } else { editing = note }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(verbatim: note.title).font(.headline).lineLimit(2)
                                Text(verbatim: note.text).foregroundStyle(.secondary).lineLimit(2)
                                HStack {
                                    Text(verbatim: note.source).lineLimit(1)
                                    Text(note.updated, style: .date)
                                    if sync.queued(note.id) { Text(String(localized: "待同步")) }
                                }.font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                            .multilineTextAlignment(.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
            Divider()
            HStack {
                Text(String(localized: "\(sync.records.count.formatted()) 条")).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Button { new = true } label: { Label(String(localized: "新建"), systemImage: "square.and.pencil") }
                    .buttonStyle(.borderedProminent)
            }.padding(16)
        }
    }
}

private struct AppleNoteEditor: View {
    @ObservedObject var sync: PersonAppleSync
    let original: AppleNote?
    @Environment(\.dismiss) private var dismiss
    @State private var value: AppleNote
    @State private var remove = false
    @State private var error: String?
    @State private var discard = false

    init(sync: PersonAppleSync, original: AppleNote? = nil, draft: CloudDraft? = nil) {
        self.sync = sync
        self.original = original
        _value = State(initialValue: original ?? AppleNote(id: UUID(), title: draft?.title ?? "",
            text: draft?.text ?? "", source: draft?.source ?? "PersonOS", created: Date(), updated: Date()))
    }

    private var changed: Bool { value != original }
    private var valid: Bool {
        (try? AppleRevision(id: value.id, note: value).validate()) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button(String(localized: "取消")) {
                    if changed && (!value.title.isEmpty || !value.text.isEmpty) { discard = true }
                    else { dismiss() }
                }
                Spacer()
                Text(String(localized: "iCloud 资料")).font(.headline)
                Spacer()
                Button(original == nil ? String(localized: "加入") : (sync.usingFolder ? String(localized: "另存副本") : String(localized: "保存"))) { submit(deleting: false) }
                    .buttonStyle(.borderedProminent).disabled(!valid || !changed || !sync.ready || sync.busy)
            }
            if sync.usingFolder {
                Label(String(localized: "明文文件 · \(sync.folderName)"), systemImage: "folder")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            TextField(String(localized: "标题"), text: $value.title).font(.headline)
            TextField(String(localized: "来源"), text: $value.source).font(.subheadline)
            TextEditor(text: $value.text).font(.body).lineSpacing(4)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.quaternary))
            CloudTagBar(text: $value.text, paths: sync.paths)
            if let error { Text(verbatim: error).foregroundStyle(.secondary) }
            if value.text.utf8.count > 400_000 || value.title.utf8.count > 2048 || value.source.utf8.count > 2048 {
                Text(String(localized: "文字过长。正文限 400 KB，标题和来源分别限 2 KB。")).foregroundStyle(.secondary)
            }
            HStack {
                Text(sync.usingFolder ? String(localized: "保存为新的明文 JSON 文件，已有文件不会被覆盖。") :
                     String(localized: "保存到当前 Apple 账号，离线改动将在联网后同步。"))
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
                if original != nil {
                    Button(String(localized: "删除"), role: .destructive) { remove = true }.disabled(sync.busy || !sync.ready)
                }
            }
        }.padding(20)
        .interactiveDismissDisabled(changed || sync.busy)
        .alert(sync.usingFolder ? String(localized: "删除文件夹里的这份文件？") : String(localized: "从 iCloud 删除这条资料？"), isPresented: $remove) {
            Button(String(localized: "删除"), role: .destructive) { submit(deleting: true) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { Text(String(localized: "删除会影响使用同一存储位置的其他设备，原始资料不受影响。")) }
        .alert(String(localized: "放弃本次编辑？"), isPresented: $discard) {
            Button(String(localized: "放弃"), role: .destructive) { dismiss() }
            Button(String(localized: "继续编辑"), role: .cancel) {}
        }
    }

    private func submit(deleting: Bool) {
        Task {
            do {
                var next = value
                next.updated = Date()
                if sync.usingFolder && original != nil {
                    next = AppleNote(id: UUID(), title: value.title, text: value.text, source: value.source,
                                     created: Date(), updated: Date())
                }
                try await sync.change(deleting ? nil : next, replacing: original)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AppleConflictReview: View {
    @ObservedObject var sync: PersonAppleSync
    let item: AppleConflict
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var choice: AppleReplica.Resolution?

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(String(localized: "选择保留的内容")).font(.headline)
                Spacer()
                Button(String(localized: "稍后处理")) { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    version(String(localized: "此设备"), note: item.edit.next.note)
                    Divider()
                    version("iCloud", note: item.other?.note)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error { Text(verbatim: error).foregroundStyle(.secondary) }
            VStack(spacing: 9) {
                if item.edit.next.note != nil && item.other?.note != nil {
                    Button(String(localized: "保留两份")) { resolve(.both) }.buttonStyle(.borderedProminent)
                }
                Button(item.edit.next.note == nil ? String(localized: "确认从 iCloud 删除") : String(localized: "使用此设备版本")) { choice = .local }
                Button(item.other?.note == nil ? String(localized: "接受 iCloud 删除") : String(localized: "使用 iCloud 版本")) { choice = .remote }
            }.disabled(sync.busy)
        }.padding(20)
        .alert(String(localized: "仅保留一个版本？"), isPresented: Binding(
            get: { choice != nil }, set: { if !$0 { choice = nil } }
        ), presenting: choice) { selected in
            Button(String(localized: "确认"), role: .destructive) { resolve(selected) }
            Button(String(localized: "取消"), role: .cancel) {}
        } message: { selected in
            Text(selected == .local ? String(localized: "下次同步将用此设备的改动替换 iCloud 的版本。") : String(localized: "将放弃此设备的待同步改动。"))
        }
    }

    private func version(_ title: String, note: AppleNote?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if let note {
                Text(verbatim: note.title).font(.headline)
                Text("\(note.source) · \(note.updated.formatted())").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: note.text).textSelection(.enabled).lineSpacing(4)
            } else { Text(String(localized: "已删除")) }
        }
    }

    private func resolve(_ option: AppleReplica.Resolution) {
        do { try sync.resolve(item, using: option); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private extension View {
    @ViewBuilder func appleSheetSize() -> some View {
        #if os(macOS)
        self.frame(width: 510, height: 520)
        #else
        self
        #endif
    }
}
