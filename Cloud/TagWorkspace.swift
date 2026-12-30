import SwiftUI

/// A branch operation uses the same rules on both platforms. Committing rechecks every revision.
struct TagWorkspace: View {
    let paths: [String]
    let scope: String
    let load: (TagOperation) async throws -> TagPreview
    let apply: (TagPreview) async throws -> TagOutcome
    let finish: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choices = Set<String>()
    @State private var filter = ""
    @State private var target = ""
    @State private var kind = TagOperation.Kind.rename
    @State private var preview: TagPreview?
    @State private var outcome: TagOutcome?
    @State private var error = ""
    @State private var busy = false
    @State private var confirming = false

    var body: some View {
        let editCount = (preview?.edits.count ?? 0).formatted()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(preview == nil ? String(localized: "整理标签") : String(localized: "确认变更")).font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(outcome == nil ? String(localized: "关闭") : String(localized: "完成")) { close() }
            }.padding(18)
            Divider()
            if let preview { review(preview) } else { editor }
            Divider()
            if !error.isEmpty { Text(verbatim: error).font(.subheadline).padding(.horizontal, 18).padding(.top, 12) }
            actions.padding(18)
        }.disabled(busy)
            .interactiveDismissDisabled(busy || outcome != nil)
            .alert(String(localized: "更新 \(editCount) 条资料？"), isPresented: $confirming) {
                Button(String(localized: "取消"), role: .cancel) {}
                Button(String(localized: "确认更新")) {
                    guard let preview else { return }
                    perform { outcome = try await apply(preview) }
                }
            } message: {
                Text(String(localized: "包括所选分支的全部下级。只修改预览中的本机资料，遇到版本冲突会停止。"))
            }
            #if os(macOS)
            .frame(width: 580, height: 600)
            #endif
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(scope).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker(String(localized: "整理方式"), selection: $kind) {
                ForEach(TagOperation.Kind.allCases) { item in Text(operationTitle(item)).tag(item) }
            }.pickerStyle(.segmented).labelsHidden()
                .onChange(of: kind) { _, next in
                    target = ""
                    error = ""
                    if next == .rename && choices.count > 1 { choices.removeAll() }
                }
            TextField(String(localized: "查找标签"), text: $filter).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    let term = ContextTags.directoryTerm(filter)
                    ForEach(paths.filter { term.isEmpty || $0.localizedStandardContains(term) }, id: \.self) { path in
                        let included = ContextTags.lineage(path).dropLast().contains { ancestor in
                            choices.contains { $0.lowercased() == ancestor.lowercased() }
                        }
                        let selected = choices.contains(path)
                        Button { pick(path) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: selected || included ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                Text(verbatim: "#" + path).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                            }.padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain).disabled(included)
                    }
                }
            }
            Divider()
            Text(destinationTitle).font(.subheadline.weight(.medium))
            TextField(kind == .move ? String(localized: "留空移到顶层") : kind == .rename ? String(localized: "新的末级名称") : String(localized: "已有标签路径"), text: $target)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled()
                .onChange(of: target) { _, _ in error = "" }
            if kind != .rename {
                let prefix = ContextTags.directoryTerm(target)
                let matches = ContextTags.suggestions(for: prefix, paths: paths).filter { !choices.contains($0) }
                if !matches.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(matches.prefix(15), id: \.self) { path in
                                Button("#" + path) { target = path }.buttonStyle(.bordered).controlSize(.small)
                            }
                        }
                    }
                }
            }
        }.padding(18)
    }

    private func operationTitle(_ kind: TagOperation.Kind) -> String {
        switch kind {
        case .rename: String(localized: "重命名")
        case .move: String(localized: "移动")
        case .merge: String(localized: "合并")
        }
    }

    private var destinationTitle: String {
        switch kind {
        case .rename: String(localized: "保留原有层级")
        case .move: String(localized: "移到以下标签内")
        case .merge: String(localized: "合并到已有标签")
        }
    }

    private func pick(_ path: String) {
        error = ""
        if choices.remove(path) != nil { return }
        if kind == .rename { choices = [path]; return }
        choices = choices.filter { !$0.lowercased().hasPrefix(path.lowercased() + "/") }
        choices.insert(path)
    }

    private func review(_ value: TagPreview) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                if let outcome {
                    Label(outcome.summary, systemImage: outcome.problem == nil ? "checkmark.circle" : "exclamationmark.triangle")
                        .font(.headline)
                }
                ForEach(value.operation.rules) { rule in
                    Text(verbatim: "#" + rule.path + " → #" + rule.destination).font(.headline)
                }
                Text(String(localized: "涉及 \(value.edits.count.formatted()) 条本机资料")).font(.subheadline).foregroundStyle(.secondary)
                ForEach(value.edits) { edit in
                    Divider()
                    Text(verbatim: edit.before.title.isEmpty ? edit.before.source : edit.before.title)
                        .fontWeight(.medium).lineLimit(2)
                    Text(verbatim: edit.before.source).font(.caption).foregroundStyle(.secondary)
                    ForEach(edit.paths) { rule in
                        Text(verbatim: "#" + rule.path + " → #" + rule.destination)
                            .font(.subheadline).foregroundStyle(.tint)
                    }
                    if edit.before.text != edit.after.text || edit.before.annotation != edit.after.annotation {
                        DisclosureGroup(String(localized: "查看修改后的文字")) {
                            Text(verbatim: [edit.after.text, edit.after.annotation].filter { !$0.isEmpty }.joined(separator: "\n"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled).padding(.vertical, 6)
                        }.font(.subheadline)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }
    }

    @ViewBuilder private var actions: some View {
        HStack {
            if outcome != nil {
                Spacer()
                Button(String(localized: "完成")) { close() }.buttonStyle(.borderedProminent)
            } else if let preview {
                Button(String(localized: "返回修改")) { self.preview = nil; error = "" }
                Spacer()
                Button(String(localized: "更新 \(preview.edits.count.formatted()) 条")) { confirming = true }
                    .buttonStyle(.borderedProminent).disabled(preview.edits.isEmpty)
            } else {
                Text(String(localized: "已选 \(choices.count.formatted()) 个分支")).font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button(String(localized: "预览变更")) {
                    perform {
                        let action = try TagOperation(kind: kind, sources: choices, target: target, directory: paths)
                        let result = try await load(action)
                        guard !result.edits.isEmpty else { throw TagOperation.Problem(String(localized: "没有可修改的本机资料。")) }
                        preview = result
                    }
                }.buttonStyle(.borderedProminent).disabled(choices.isEmpty)
            }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do { try await action() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func close() {
        if let outcome {
            let options = Set(preview?.operation.destinations ?? [])
            finish(outcome.problem == nil && options.count == 1 ? options.first : nil)
        }
        dismiss()
    }
}

struct TagProjectItem: Identifiable, Sendable {
    let id, title, source, text: String
}

struct TagProjectPage: Sendable {
    let items: [TagProjectItem]
    var notice: String = ""
}

/// This view never sends the selected project name to a cloud service. It only filters loaded copies.
struct TagProjectBrowser: View {
    let localPaths: [String]
    let cloudPaths: [String]
    let local: (String) async throws -> TagProjectPage
    let other: (String) -> [TagProjectItem]
    let browse: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String?
    @State private var rows = [TagProjectItem]()
    @State private var query = ""
    @State private var loading = false
    @State private var issue = ""
    private var paths: [String] {
        let term = ContextTags.directoryTerm(query)
        return ContextTags.suggestions(for: "", paths: (localPaths + cloudPaths).sorted())
            .filter { term.isEmpty || $0.localizedStandardContains(term) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if selected != nil {
                    Button { selected = nil; rows = []; issue = ""; loading = false } label: { Image(systemName: "chevron.left") }
                        .accessibilityLabel(String(localized: "返回目录"))
                }
                Text(verbatim: selected.map { "#" + $0 } ?? String(localized: "跨空间浏览")).font(.headline).lineLimit(2)
                Spacer()
                Button(String(localized: "关闭")) { dismiss() }
            }.padding(18)
            Divider()
            if let selected {
                let items = rows + other(selected)
                List {
                    if loading { ProgressView().controlSize(.small) }
                    if !issue.isEmpty { Text(verbatim: issue).foregroundStyle(.secondary) }
                    ForEach(Dictionary(grouping: items, by: \.source).sorted(by: { $0.key < $1.key }), id: \.key) { group in
                        Section(group.key + " · " + group.value.count.formatted()) {
                            ForEach(group.value) { item in
                                DisclosureGroup {
                                    Text(verbatim: item.text)
                                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(.vertical, 6)
                                } label: {
                                    Text(verbatim: item.title.isEmpty ? item.source : item.title).lineLimit(2)
                                }
                            }
                        }
                    }
                    if items.isEmpty && !loading { Text(String(localized: "暂无匹配资料")).foregroundStyle(.secondary) }
                }
                if localPaths.contains(where: { $0.lowercased() == selected.lowercased() }) {
                    Button(String(localized: "在时间线查看原件")) { browse(selected); dismiss() }
                        .buttonStyle(.bordered).padding(14)
                }
            } else {
                TextField(String(localized: "查找标签"), text: $query).textFieldStyle(.roundedBorder).padding(14)
                List(paths, id: \.self) { path in
                    Button { selected = path } label: {
                        HStack {
                            Text(verbatim: "#" + path).lineLimit(2)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                Text(String(localized: "按标签查看本机与已打开云空间的资料。各处副本分开展示。"))
                    .font(.footnote).foregroundStyle(.secondary).padding(14)
            }
        }
        .task(id: selected) {
            guard let selected, localPaths.contains(where: { $0.lowercased() == selected.lowercased() }) else { return }
            loading = true
            do {
                let entries = try await local(selected)
                if !Task.isCancelled { rows = entries.items; issue = entries.notice }
            } catch {
                if !Task.isCancelled { issue = String(localized: "部分本机资料暂不可用，请返回时间线重试。") }
            }
            if !Task.isCancelled { loading = false }
        }
        #if os(macOS)
        .frame(width: 570, height: 570)
        #endif
    }
}
