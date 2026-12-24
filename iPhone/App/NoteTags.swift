import SwiftUI

struct ComposerTags {
    let text: String
    let selection: Range<String.Index>
    let prefix: String?

    init(_ text: String, range: Range<String.Index>?) {
        self.text = text
        // SwiftUI can publish text and caret updates in separate passes. Only slice at
        // boundaries from this string, even if the previous value used a different encoding.
        func boundary(_ candidate: String.Index) -> String.Index? {
            if candidate == text.endIndex { return text.endIndex }
            guard candidate < text.endIndex else { return nil }
            return text.indices.first { $0 == candidate }
        }
        if let range, let lower = boundary(range.lowerBound),
           let upper = range.isEmpty ? lower : boundary(range.upperBound), lower <= upper {
            selection = lower..<upper
        } else {
            selection = text.endIndex..<text.endIndex
        }
        prefix = selection.isEmpty ? ContextTags.fragment(in: String(text[..<selection.lowerBound])) : nil
    }

    /// Keep text after the cursor intact. Replacing suggestions consumes only the active tag.
    func inserting(_ path: String?) -> (String, String.Index) {
        var left = String(text[..<selection.lowerBound])
        var right = String(text[selection.upperBound...])
        if let path, let prefix {
            left.removeLast(prefix.count + 1)
            let range = NSRange(location: left.utf16.count, length: prefix.utf16.count + 1)
            let edit = ContextTags.completion(in: text, replacing: range, with: path)
            left += edit.replacement
            right = (text as NSString).substring(from: NSMaxRange(edit.range))
        } else {
            if !left.isEmpty && left.last?.isWhitespace != true { left += " " }
            left += "#"
        }
        let result = left + right
        return (result, result.index(result.startIndex, offsetBy: left.count))
    }
}

struct TagKeyboard: View {
    let paths: [String]
    @Binding var text: String
    @Binding var selection: TextSelection?
    let refocus: () -> Void

    private var active: ComposerTags {
        let range: Range<String.Index>?
        if case .selection(let selected) = selection?.indices { range = selected } else { range = nil }
        return ComposerTags(text, range: range)
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { insert(nil) } label: {
                Image(systemName: "tag").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
            }.font(.subheadline.weight(.medium)).fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("插入标签")
            if let prefix = active.prefix {
                if !prefix.isEmpty && !prefix.hasSuffix("/") {
                    Button { insert(prefix + "/") } label: {
                        Image(systemName: "arrow.turn.down.right").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("子标签")
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 14) {
                        ForEach(ContextTags.suggestions(for: prefix, paths: paths).prefix(12), id: \.self) { path in
                            Button { insert(path) } label: {
                                Text(verbatim: "#" + path).font(.subheadline).lineLimit(1).frame(minHeight: 44)
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
    }

    private func insert(_ path: String?) {
        let (updated, caret) = active.inserting(path)
        text = updated
        selection = TextSelection(insertionPoint: caret)
        refocus()
    }
}

struct TagBrowser: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var apple: PersonAppleSync
    @EnvironmentObject private var cloud: PersonCloud
    @State private var managing = false
    @State private var projects = false
    @State private var term = ""
    let select: (String) -> Void

    var body: some View {
        let query = ContextTags.directoryTerm(term)
        let synced = (apple.enabled ? apple.paths : []) + (cloud.signedIn ? cloud.paths : [])
        let paths = ContextTags.suggestions(for: "", paths: session.tagPaths + synced)
            .filter { query.isEmpty || $0.localizedStandardContains(query) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        NavigationStack {
            List {
                if let failure = session.tagError {
                    Text(failure).foregroundStyle(.secondary).font(.callout)
                }
                if paths.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "暂无标签" : "没有匹配的标签", systemImage: "tag",
                                           description: query.isEmpty ? Text("写手记时输入 #阅读/设计，按层级整理资料。") : nil)
                        .listRowBackground(Color.clear)
                }
                ForEach(paths, id: \.self) { path in
                    let components = path.split(separator: "/")
                    Button {
                        select(path)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            if components.count > 1 {
                                Image(systemName: "arrow.turn.down.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            Text(verbatim: "#" + path)
                                .fontWeight(components.count == 1 ? .medium : .regular)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .padding(.leading, CGFloat(min(max(components.count - 2, 0), 4) * 12))
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            .navigationTitle("标签").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $term, prompt: "搜索标签")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("整理", systemImage: "tag.square") { managing = true }.disabled(session.editableTagPaths.isEmpty)
                }
                ToolbarItem(placement: .bottomBar) {
                    Button("跨空间浏览", systemImage: "square.stack") { projects = true }
                }
            }
            .sheet(isPresented: $managing) {
                TagWorkspace(paths: session.editableTagPaths,
                             scope: "只修改此 iPhone 上的手记。Mac 与云端已有的副本保持原样。",
                             load: { try TagPreview($0, documents: session.tagDocuments()) },
                             apply: { try session.applyTags($0) },
                             finish: { path in
                                 if let path { select(path); dismiss() }
                             })
            }
            .sheet(isPresented: $projects) {
                TagProjectBrowser(localPaths: session.tagPaths, cloudPaths: apple.paths + cloud.paths,
                                  local: { path in try await entries(path) },
                                  other: { apple.projectItems($0, hosted: cloud) },
                                  browse: { path in select(path); dismiss() })
            }
            .task(id: session.device) { await session.refreshTags() }
            .refreshable { await session.refreshTags() }
        }
    }

    private func entries(_ path: String) async throws -> TagProjectPage {
        let identity = session.device
        var entries = session.notes.filter { ContextTags.matches(path, in: $0.text) }.map {
            TagProjectItem(id: "phone-" + $0.id.uuidString, title: $0.title, source: "此 iPhone", text: $0.text)
        }
        // Never send a private cloud-only tag to the paired Mac.
        if session.hasPairedTag(path), let mac = session.mac {
            do {
                let rows = try await mac.list(scope: "all", query: "#" + path, limit: 40)
                guard session.device == identity, !session.closed else { throw CancellationError() }
                entries += rows.map { TagProjectItem(id: "mac-" + $0.id, title: $0.title,
                                                      source: "Mac · " + $0.source, text: $0.text) }
                return TagProjectPage(items: entries, notice: rows.count == 40 ?
                    "Mac 仅列出最近 40 条摘要。请在时间线查看原件。" : "")
            } catch {
                guard session.device == identity, !session.closed else { throw CancellationError() }
                return TagProjectPage(items: entries, notice: "Mac 暂不可用，本次未列出 Mac 上的资料。")
            }
        }
        return TagProjectPage(items: entries)
    }
}
