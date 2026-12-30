import SwiftUI

struct TagCount: Identifiable, Sendable {
    let path: String
    let count: Int
    var id: String { path.lowercased() }
    var depth: Int { path.split(separator: "/").count }
}

extension LocalStore {
    func tagDirectory(visibleOnly: Bool = false) throws -> [TagCount] {
        let condition = visibleOnly
            ? "WHERE NOT EXISTS (SELECT 1 FROM policy WHERE key IN (o.channel,'local-journal:'||o.id) AND value='off')" : ""
        return try archive().db.run("""
            SELECT t.path, count(*) AS amount, max(o.updated)
            FROM original_tags t JOIN originals o ON o.id=t.item
            \(condition)
            GROUP BY t.folded ORDER BY amount DESC, max(o.updated) DESC, t.folded
            """).map { TagCount(path: $0["path"], count: Int($0["amount"]) ?? 0) }
    }
}

struct TagDirectoryButton: View {
    @ObservedObject var m: PersonModel
    @State private var showing = false
    @State private var managing = false
    @State private var projects = false
    @State private var filter = ""
    @State private var rows = [TagCount]()
    @State private var folded = Set<String>()
    @State private var loading = true
    @State private var issue = ""
    private var term: String { ContextTags.directoryTerm(filter) }
    private var visible: [TagCount] {
        if !term.isEmpty { return rows.filter { $0.path.localizedStandardContains(term) } }
        return rows.filter { item in
            ContextTags.lineage(item.id).dropLast().allSatisfy { !folded.contains($0) }
        }
    }

    var body: some View {
        POSIconButton(symbol: "number", label: String(localized: "按标签浏览"), filled: ContextTags.filter(m.query) != nil) {
            showing = true
        }.popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
                    TextField(String(localized: "查找标签"), text: $filter).textFieldStyle(.plain)
                }.font(.posBody).padding(10).background(Color.soft, in: RoundedRectangle(cornerRadius: 9))
                if loading { ProgressView().controlSize(.small) }
                else if rows.isEmpty {
                    Text(issue.isEmpty ? String(localized: "在手记中输入 #项目/进展 来添加标签。") : issue)
                        .font(.posBody).foregroundStyle(Color.hint).padding(.vertical, 12)
                } else if visible.isEmpty {
                    Text(String(localized: "没有匹配的标签")).foregroundStyle(Color.hint)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(visible) { row in entry(row) }
                        }
                    }.frame(height: min(340, CGFloat(visible.count) * 36))
                }
                Divider()
                HStack {
                    Button(String(localized: "跨空间浏览")) { showing = false; projects = true }.buttonStyle(POSChoice())
                    Spacer()
                    Button(String(localized: "整理标签")) { showing = false; managing = true }.buttonStyle(POSChoice())
                        .disabled(loading || rows.isEmpty)
                }
            }.padding(14).frame(width: 330).task {
                loading = true
                do {
                    rows = try await m.local.tagDirectory().sorted {
                        $0.id.split(separator: "/").lexicographicallyPrecedes($1.id.split(separator: "/"))
                    }
                    issue = ""
                } catch { issue = String(localized: "无法读取标签。") }
                loading = false
            }.onDisappear { filter = "" }
        }
        .sheet(isPresented: $managing) {
            TagWorkspace(paths: rows.map(\.path),
                         scope: String(localized: "修改本机手记、个人批注和剪藏标签。保留导入正文及其他设备上的副本。"),
                         load: { try await m.local.previewTags($0) },
                         apply: { value in
                             guard m.canPresent else { throw LocalFailure(String(localized: "请先解锁。")) }
                             let result = try await m.local.applyTags(value)
                             m.reload()
                             return result
                         },
                         finish: { path in if let path { browse(path) } })
        }
        .sheet(isPresented: $projects) {
            MacProjectDirectory(m: m, apple: m.appleSync, cloud: m.hosted, paths: rows.map(\.path), browse: browse)
        }
    }

    private func browse(_ path: String) {
        showing = false
        m.quickFind()
        m.category = .all
        m.query = "#" + path
    }

    private func entry(_ row: TagCount) -> some View {
        let hasChildren = term.isEmpty && rows.contains { $0.id.hasPrefix(row.id + "/") }
        return HStack(spacing: 5) {
            if hasChildren {
                POSIconButton(symbol: folded.contains(row.id) ? "chevron.right" : "chevron.down",
                              label: String(localized: "展开或折叠 \(row.path)")) {
                    if !folded.insert(row.id).inserted { folded.remove(row.id) }
                }
            } else { Color.clear.frame(width: POS.posSizeBadge, height: 1) }
            Button {
                browse(row.path)
            } label: {
                HStack {
                    Text(verbatim: "#" + (term.isEmpty ? String(row.path.split(separator: "/").last ?? "") : row.path))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(String(row.count)).monospacedDigit().foregroundStyle(Color.muted)
                }.frame(height: 34).contentShape(Rectangle())
            }.buttonStyle(.plain).help("#" + row.path)
        }.padding(.leading, term.isEmpty ? CGFloat(min(row.depth - 1, 6)) * 14 : 0)
            .font(.posBody).foregroundStyle(ContextTags.filter(m.query)?.lowercased() == row.id ? Color.iris : Color.ink)
    }
}

extension LocalStore {
    /// Read only editable fields for candidates. Preserve imported bodies, conversations and file references.
    private func tagDocuments(_ operation: TagOperation, archive: Archive) throws -> [TagDocument] {
        let placeholders = operation.paths.map { _ in "?" }.joined(separator: ",")
        return try archive.db.run("""
            SELECT id, channel, version, source, title, note, tags,
                   CASE WHEN channel='manual' AND kind='journal' THEN body ELSE '' END AS owned
            FROM originals WHERE id IN (SELECT item FROM original_tags WHERE folded IN (\(placeholders)))
              AND ((channel='manual' AND kind='journal') OR channel IN ('browser','files','agents'))
            """, operation.paths).map { row in
                let all = try JSONDecoder().decode([String].self, from: Data(row["tags"].utf8))
                let annotation = row["note"]
                let owned = Set(ContextTags.paths(in: annotation).map { $0.lowercased() })
                let tags = ["manual", "browser"].contains(row["channel"]) ? all :
                    all.filter { owned.contains($0.lowercased()) }
                return TagDocument(id: row["id"], revision: row["version"], title: row["title"],
                                   source: row["source"], text: row["owned"], annotation: annotation, tags: tags)
            }
    }

    func previewTags(_ operation: TagOperation) throws -> TagPreview {
        try TagPreview(operation, documents: tagDocuments(operation, archive: archive()))
    }

    func applyTags(_ preview: TagPreview) throws -> TagOutcome {
        let store = try archive()
        let directory = try tagDirectory().map(\.path)
        try preview.revalidate(documents: tagDocuments(preview.operation, archive: store), directory: directory)
        var saved = 0
        for edit in preview.edits {
            do {
                try Task.checkCancellation()
                guard var record = try store.get(edit.id), record.itemVersion == Int(edit.before.revision),
                      let channel = try store.db.run("SELECT channel FROM originals WHERE id=?", [edit.id]).first?["channel"]
                else { throw LocalFailure(String(localized: "原件已变更，请重新预览。")) }
                if channel == "manual" && record.kind == "journal" {
                    if record.text != edit.after.text {
                        let body = edit.after.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        record.title = String(body.prefix(500).split(whereSeparator: \.isNewline).first?.prefix(75) ?? "")
                    }
                    record.text = edit.after.text
                }
                let untouched = record.tags.filter { !edit.before.tags.contains($0) }
                record.tags = untouched + edit.after.tags
                record.note = edit.after.annotation
                record.updated = Date().timeIntervalSince1970
                _ = try store.save(record, channel: channel, annotation: true)
                saved += 1
            } catch {
                return TagOutcome(saved: saved, problem: String(localized: "已停止。请刷新并核对原件后重新预览。"))
            }
        }
        return TagOutcome(saved: saved, problem: nil)
    }

    func tagProject(_ path: String) throws -> [TagProjectItem] {
        let rows = try search("#" + path, limit: 200)
        return rows.map { row in
            TagProjectItem(id: "mac-" + row.id, title: row.title, source: "Mac · " + row.source,
                           text: [row.capture?.note ?? "", row.capture?.text ?? row.subtitle]
                            .filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }
}

private struct MacProjectDirectory: View {
    @ObservedObject var m: PersonModel
    @ObservedObject var apple: PersonAppleSync
    @ObservedObject var cloud: PersonCloud
    let paths: [String]
    let browse: (String) -> Void
    var body: some View {
        TagProjectBrowser(localPaths: paths, cloudPaths: apple.paths + cloud.paths,
                          local: {
                              let items = try await m.local.tagProject($0)
                              return TagProjectPage(items: items, notice: items.count == 200 ?
                                  String(localized: "本机仅列出最近 200 条摘要。请在时间线查看原件。") : "")
                          },
                          other: { apple.projectItems($0, hosted: cloud) }, browse: browse)
    }
}
