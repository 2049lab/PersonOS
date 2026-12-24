import SwiftUI
import UniformTypeIdentifiers

extension KristalLibrary.CardSummary {
    func matches(_ text: String) -> Bool {
        text.isEmpty || ([title, topic] + aliases).contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct KnowledgeLibraryBar: View {
    @ObservedObject var shelf: KnowledgeShelf
    @State private var removing: KristalLibrary.Book?
    @State private var exporting: KristalLibrary.Book?
    @State private var browsing = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical").foregroundStyle(POS.posTextMuted).accessibilityLabel("知识库")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 16) {
                        tab(nil, "全部卡片", shelf.catalog.count).id("")
                        ForEach(shelf.libraries) { book in
                            tab(book.id, book.name, book.cardIDs.count).id(book.id)
                        }
                    }
                }
                .onChange(of: shelf.libraryID, initial: true) { proxy.scrollTo(shelf.libraryID ?? "") }
            }
            Button { browsing = true } label: {
                Label("目录", systemImage: "list.bullet")
            }.disabled(shelf.cardsJSON == nil)
            .popover(isPresented: $browsing, arrowEdge: .bottom) {
                BookContents(shelf: shelf) { id in
                    browsing = false
                    shelf.showCard(id)
                }
            }
            Button { shelf.outline = KnowledgeOutline(shelf: shelf, original: nil) } label: {
                Label("新建知识库", systemImage: "plus")
            }.disabled(shelf.catalog.isEmpty)
            if let book = shelf.library {
                Menu {
                    Button("编辑名称与卡片…") { shelf.outline = KnowledgeOutline(shelf: shelf, original: book) }
                    Button("导出原卡…") { exporting = book }.disabled(book.missing > 0)
                    Divider()
                    Button("删除知识库…", role: .destructive) { removing = book }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("知识库操作").help("编辑、导出或删除知识库")
            }
        }
        .font(.posControl).buttonStyle(.plain).foregroundStyle(POS.posTextSecond)
        .padding(.horizontal, 8).frame(height: 32)
        .disabled(shelf.cardsLoading)
        .alert("删除知识库？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { book in
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { Task { await shelf.remove(book) } }
        } message: { book in
            Text("只删除「\(book.name)」的目录。所有卡片和其他知识库都会保留。")
        }
        .alert("导出 \(exporting?.cardIDs.count ?? 0) 张完整原卡？",
               isPresented: Binding(get: { exporting != nil }, set: { if !$0 { exporting = nil } }),
               presenting: exporting) { book in
            Button("取消", role: .cancel) {}
            Button("选择保存位置…") {
                let panel = NSSavePanel()
                panel.nameFieldStringValue = book.name.replacingOccurrences(of: "/", with: "-") + ".jsonl"
                panel.allowedContentTypes = [UTType(filenameExtension: "jsonl") ?? .data]
                if panel.runModal() == .OK, let url = panel.url {
                    Task { await shelf.export(book, to: url) }
                }
            }
        } message: { _ in
            Text("本地 JSONL 副本包含卡片全文和所有原始字段，可能含私人案例、出处和文件路径。请在转发前检查内容。")
        }
    }

    private func tab(_ id: String?, _ name: String, _ count: Int) -> some View {
        let active = id == shelf.libraryID
        return Button {
            if !active { shelf.targetCard = nil; Task { await shelf.select(id) } }
        } label: {
            HStack(spacing: 5) {
                Text(name).fontWeight(active ? .semibold : .regular).lineLimit(1).frame(maxWidth: 210)
                Text(String(count)).font(.posTime).foregroundStyle(POS.posTextMuted)
            }
            .foregroundStyle(active ? POS.posTextAccent : POS.posTextSecond)
            .frame(height: 31)
            .overlay(alignment: .bottom) {
                if active { Capsule().fill(POS.posTextAccent).frame(height: 2) }
            }.contentShape(Rectangle())
        }.help(name).accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct BookContents: View {
    @ObservedObject var shelf: KnowledgeShelf
    let open: (String) -> Void
    @State private var query = ""

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: shelf.catalog.map { ($0.id, $0) })
        let ordered = shelf.library?.cardIDs.compactMap { byID[$0] } ?? shelf.catalog
        VStack(alignment: .leading, spacing: 10) {
            Text(shelf.library?.name ?? "全部卡片").font(.posTitle).lineLimit(1)
            TextField("搜索标题、别名或主题", text: $query).textFieldStyle(.roundedBorder)
            if let book = shelf.library, book.missing > 0 {
                Text("另有 \(book.missing) 张卡片暂不可读，已保留引用。").font(.posMeta)
            }
            List(ordered.filter { $0.matches(query) }) { card in
                Button { open(card.id) } label: {
                    HStack {
                        Text(card.title).lineLimit(1)
                        Spacer()
                        Text(card.topic).font(.posMeta).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).padding(.vertical, 3)
            }.listStyle(.plain)
        }.padding(16).frame(width: 380, height: 444)
    }
}

struct KnowledgeLibraryEditor: View {
    @ObservedObject var shelf: KnowledgeShelf
    let original: KristalLibrary.Book?
    @ObservedObject var outline: KnowledgeOutline
    private var ids: [String] {
        get { outline.ids }
        nonmutating set { outline.ids = newValue }
    }
    @State private var query = ""
    @State private var topic = ""
    @State private var error: String?

    init(shelf: KnowledgeShelf, original: KristalLibrary.Book?, draft: KnowledgeOutline? = nil) {
        self.shelf = shelf
        self.original = original
        self.outline = draft ?? KnowledgeOutline(shelf: shelf, original: original)
    }

    var body: some View {
        let byID = Dictionary(uniqueKeysWithValues: shelf.catalog.map { ($0.id, $0) })
        let selected = Set(ids)
        let source = outline.source
        let matches = source.filter { (topic.isEmpty || topic == $0.topic) && $0.matches(query) }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(original == nil ? "知识库草稿" : "编辑知识库").font(.posSection)
                Spacer()
                if let book = shelf.library, original == nil {
                    Toggle("仅从「\(book.name)」选卡", isOn: $outline.currentOnly).toggleStyle(.checkbox)
                        .disabled(!selected.isSubset(of: Set(book.cardIDs)))
                        .lineLimit(1).onChange(of: outline.currentOnly) { topic = "" }
                }
            }
            TextField("知识库名称", text: $outline.name).textFieldStyle(.roundedBorder)
            HStack(spacing: 16) {
                VStack(spacing: 10) {
                    HStack {
                        TextField("搜索标题或别名", text: $query).textFieldStyle(.roundedBorder)
                        Picker("主题", selection: $topic) {
                            Text("全部主题").tag("")
                            ForEach(Set(source.map(\.topic)).sorted(), id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().frame(width: 132)
                    }.frame(height: 26)
                    HStack {
                        Text("可选 · \(matches.count)").foregroundStyle(.secondary)
                        Spacer()
                        Button("选中全部结果") { ids += matches.map(\.id).filter { !selected.contains($0) } }
                            .disabled(matches.allSatisfy { selected.contains($0.id) })
                    }.frame(height: 23)
                    List(matches) { card in
                        Toggle(isOn: Binding(get: { ids.contains(card.id) }, set: { on in
                            if on { if !ids.contains(card.id) { ids.append(card.id) } }
                            else { ids.removeAll { $0 == card.id } }
                        })) {
                            Text(card.title).lineLimit(1).help(card.title)
                        }.toggleStyle(.checkbox).padding(.vertical, 3)
                    }.listStyle(.inset)
                }
                Divider()
                VStack(spacing: 10) {
                    HStack {
                        Text("已选 · \(ids.count)").font(.posTitle)
                        Spacer()
                        Button("清空") { ids.removeAll() }.disabled(ids.isEmpty)
                    }.frame(height: 26)
                    Text("拖动调整顺序。移出知识库会保留原卡。").font(.posMeta)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).frame(height: 23)
                    List {
                        ForEach(ids, id: \.self) { id in
                            HStack {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                                Text(byID[id]?.title ?? "").lineLimit(1)
                                Spacer()
                                Button { ids.removeAll { $0 == id } } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                                }.buttonStyle(.plain).help("移出知识库")
                            }.padding(.vertical, 3)
                        }.onMove { ids.move(fromOffsets: $0, toOffset: $1) }
                    }.listStyle(.inset)
                }
            }
            if let book = original, book.missing > 0 {
                Text("另有 \(book.missing) 张暂不可读的卡片，保存时保留这些引用。").font(.posMeta)
            }
            if let error { Text(error).foregroundStyle(POS.posTextDanger).font(.posControl) }
            HStack {
                Button("取消") { shelf.outline = nil }.buttonStyle(POSChoice())
                Button("保存知识库") {
                    Task {
                        guard outline.revision == shelf.cardsRevision else {
                            error = "卡片已更新，请取消并重新整理。"
                            return
                        }
                        if await shelf.save(original, name: outline.name, ids: ids) { shelf.outline = nil }
                        else { error = shelf.cardsError }
                    }
                }.buttonStyle(POSChoice(primary: true))
                .disabled(outline.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || ids.isEmpty)
                Spacer()
            }
        }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity).disabled(shelf.cardsLoading)
    }
}
