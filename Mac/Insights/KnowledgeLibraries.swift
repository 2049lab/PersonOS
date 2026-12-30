import SwiftUI
import UniformTypeIdentifiers

extension KristalLibrary.CardSummary {
    func matches(_ text: String) -> Bool {
        text.isEmpty || ([title, topic] + aliases).contains { $0.localizedCaseInsensitiveContains(text) }
    }
}

struct KnowledgeLibraryBar: View {
    @ObservedObject var shelf: KnowledgeShelf
    var window: KnowledgeCardWindow? = nil
    var methodCount: Int?
    var showingMethods: Binding<Bool> = .constant(false)
    @State private var removing: KristalLibrary.Book?
    @State private var exporting: KristalLibrary.Book?
    @State private var browsing = false
    var onBrowse: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "books.vertical").foregroundStyle(POS.posTextMuted).accessibilityLabel("知识库")
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: POS.posSpace4) {
                        tab(nil, "全部卡片", window?.ids.count ?? shelf.catalog.count).id("")
                        if let methodCount {
                            tab(nil, "研究方法", methodCount, methods: true)
                        }
                        ForEach(shelf.libraries) { book in
                            let count = window.map { $0.ids.intersection(book.cardIDs).count } ?? book.cardIDs.count
                            tab(book.id, book.name, count).id(book.id)
                        }
                    }
                }
                .onChange(of: shelf.libraryID, initial: true) { proxy.scrollTo(shelf.libraryID ?? "") }
            }
            if !showingMethods.wrappedValue { cardActions }
        }
        .font(.posControl).buttonStyle(.plain).foregroundStyle(POS.posTextSecond)
        .padding(.horizontal, POS.posSpace8).frame(height: POS.posSizeButton)
        .onChange(of: browsing) { onBrowse(browsing) }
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
            if window != nil { Text("将导出整个知识库，包括所选时间以外的卡片。") }
            Text("本地 JSONL 副本包含卡片全文和所有原始字段，可能含私人案例、出处和文件路径。请在转发前检查内容。")
        }
    }

    private var cardActions: some View {
        Group {
            Button { browsing = true } label: {
                Label("目录", systemImage: "list.bullet")
            }.fixedSize().disabled(shelf.cardsJSON == nil || window?.visible == 0).help("浏览并搜索卡片目录")
            .popover(isPresented: $browsing, arrowEdge: .bottom) {
                BookContents(shelf: shelf, visibleIDs: window?.ids) { id in
                    browsing = false
                    shelf.showCard(id)
                }
            }
            Button { shelf.outline = KnowledgeOutline(shelf: shelf, original: nil) } label: {
                Label("新建知识库", systemImage: "plus")
            }.fixedSize().disabled(shelf.catalog.isEmpty)
            if let book = shelf.library {
                Menu {
                    Button(window == nil ? "编辑名称与卡片…" : "编辑完整知识库…") {
                        shelf.outline = KnowledgeOutline(shelf: shelf, original: book)
                    }
                    Button(window == nil ? "导出原卡…" : "导出整库原卡…") { exporting = book }.disabled(book.missing > 0)
                    Divider()
                    Button("删除知识库…", role: .destructive) { removing = book }
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("知识库操作").help("编辑、导出或删除知识库")
            }
        }
        .disabled(shelf.cardsLoading)
    }

    private func tab(_ id: String?, _ name: String, _ count: Int, methods: Bool = false) -> some View {
        let active = methods ? showingMethods.wrappedValue : !showingMethods.wrappedValue && id == shelf.libraryID
        return Button {
            guard !active else { return }
            showingMethods.wrappedValue = methods
            if !methods && id != shelf.libraryID { shelf.targetCard = nil; Task { await shelf.select(id) } }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: name).fontWeight(active ? .medium : .regular).lineLimit(1)
                    .truncationMode(.middle).frame(maxWidth: 180)
                Text(count.formatted()).font(.posTime).foregroundStyle(active ? POS.posTextAccent : POS.posTextMuted)
            }
            .foregroundStyle(active ? POS.posTextAccent : POS.posTextSecond)
            .padding(.horizontal, POS.posSpace12).frame(height: POS.posSizeButton).posSelection(active)
        }
        .disabled(!methods && shelf.cardsLoading)
        .help(name).accessibilityLabel(name).accessibilityValue(methods ? "\(count) 种方法" : "\(count) 张卡片")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct BookContents: View {
    @ObservedObject var shelf: KnowledgeShelf
    let visibleIDs: Set<String>?
    let open: (String) -> Void
    @State private var query = ""

    var body: some View {
        let title = shelf.library?.name ?? "全部卡片"
        let byID = Dictionary(uniqueKeysWithValues: shelf.catalog.map { ($0.id, $0) })
        let ordered = shelf.library?.cardIDs.compactMap { byID[$0] } ?? shelf.catalog
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ordered.filter { (visibleIDs?.contains($0.id) ?? true) && $0.matches(term) }
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack {
                Text(verbatim: title).font(.posTitle).lineLimit(1).truncationMode(.middle).help(title)
                Spacer()
                Text("\(matches.count) 张").font(.posTime).fixedSize().foregroundStyle(POS.posTextMuted)
            }
            MemorySearchField(title: "搜索标题、别名或主题", query: $query, findFocus: shelf.findFocus, autofocus: true)
            if let book = shelf.library, book.missing > 0 {
                Text("另有 \(book.missing) 张卡片暂不可读，已保留引用。").font(.posMeta)
            }
            List(matches) { card in
                Button { open(card.id) } label: {
                    HStack {
                        Text(verbatim: card.title).font(.posControl).lineLimit(2).help(card.title)
                        Spacer(minLength: POS.posSpace4)
                        Text(verbatim: card.topic).font(.posMeta).foregroundStyle(POS.posTextMuted)
                            .lineLimit(1).frame(maxWidth: 96, alignment: .trailing).help(card.topic)
                    }.frame(minHeight: POS.posSizeButton).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .listStyle(.plain)
            .overlay {
                if matches.isEmpty {
                    VStack(spacing: POS.posSpace12) {
                        Text("没有匹配的卡片").font(.posBody).foregroundStyle(POS.posTextMuted)
                        Button("清除搜索") { query = "" }.buttonStyle(POSChoice())
                    }
                }
            }
        }.padding(POS.posSpace16).frame(width: 380, height: 444)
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
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = source.filter { (topic.isEmpty || topic == $0.topic) && $0.matches(term) }
        let name = outline.name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            HStack {
                Text(original == nil ? "知识库草稿" : "编辑知识库").font(.posSection)
                Spacer()
                if let book = shelf.library, original == nil {
                    let restricted = !selected.isSubset(of: Set(book.cardIDs))
                    Toggle("仅从「\(book.name)」选卡", isOn: $outline.currentOnly).toggleStyle(.checkbox)
                        .disabled(restricted).lineLimit(1).truncationMode(.middle)
                        .help(restricted ? "请先移出其他知识库的卡片" : "只显示「\(book.name)」的卡片")
                        .onChange(of: outline.currentOnly) { topic = "" }
                }
            }
            HStack {
                TextField("知识库名称", text: $outline.name).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("知识库名称")
                if name.count > 60 {
                    Text("\(name.count) / 80").font(.posTime)
                        .foregroundStyle(name.count > 80 ? POS.posTextDanger : POS.posTextMuted)
                }
            }
            HStack(spacing: 16) {
                VStack(spacing: 10) {
                    HStack {
                        MemorySearchField(title: "搜索标题或别名", query: $query, findFocus: shelf.findFocus)
                        Picker("主题", selection: $topic) {
                            Text("全部主题").tag("")
                            ForEach(Set(source.map(\.topic)).sorted(), id: \.self) { Text($0).tag($0) }
                        }.labelsHidden().frame(width: 110).help(topic.isEmpty ? "全部主题" : topic)
                    }.frame(height: POS.posSizeButton)
                    HStack {
                        Text("可选 · \(matches.count)").foregroundStyle(.secondary)
                        Spacer()
                        Button("选中全部结果") { ids += matches.map(\.id).filter { !selected.contains($0) } }
                            .disabled(matches.allSatisfy { selected.contains($0.id) })
                    }.frame(height: 23)
                    List(matches) { card in
                        Toggle(isOn: Binding(get: { selected.contains(card.id) }, set: { on in
                            if on { if !ids.contains(card.id) { ids.append(card.id) } }
                            else { ids.removeAll { $0 == card.id } }
                        })) {
                            Text(verbatim: card.title).lineLimit(2).help(card.title)
                        }.toggleStyle(.checkbox).padding(.vertical, 3)
                    }.listStyle(.inset)
                    .overlay {
                        if matches.isEmpty {
                            VStack(spacing: POS.posSpace12) {
                                Text("没有可选卡片").font(.posBody).foregroundStyle(POS.posTextMuted)
                                if !term.isEmpty || !topic.isEmpty {
                                    Button("清除筛选") { query = ""; topic = "" }.buttonStyle(POSChoice())
                                } else if outline.currentOnly {
                                    Button("查看全部卡片") { outline.currentOnly = false }.buttonStyle(POSChoice())
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
                Divider()
                VStack(spacing: 10) {
                    HStack {
                        Text("已选 · \(ids.count)").font(.posTitle)
                        Spacer()
                        Button("清空") { ids.removeAll() }.disabled(ids.isEmpty)
                    }.frame(height: POS.posSizeButton)
                    Text("拖动调整顺序。移出知识库会保留原卡。").font(.posMeta)
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).frame(height: 23)
                    List {
                        ForEach(ids, id: \.self) { id in
                            HStack {
                                let title = byID[id]?.title ?? "卡片暂不可读"
                                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
                                Text(verbatim: title).lineLimit(2).help(title)
                                Spacer(minLength: POS.posSpace4)
                                Button { ids.removeAll { $0 == id } } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                                        .frame(width: POS.posSizeBadge, height: POS.posSizeBadge).contentShape(Rectangle())
                                }.buttonStyle(.plain).help("移出知识库").accessibilityLabel("移出「\(title)」")
                            }.padding(.vertical, 3)
                        }.onMove { ids.move(fromOffsets: $0, toOffset: $1) }
                    }.listStyle(.inset)
                    .overlay {
                        if ids.isEmpty {
                            Text("从左侧选择卡片").font(.posBody).foregroundStyle(POS.posTextMuted)
                        }
                    }
                }.frame(maxWidth: .infinity)
            }
            if let book = original, book.missing > 0 {
                Text("另有 \(book.missing) 张暂不可读的卡片，保存时保留这些引用。").font(.posMeta)
            }
            if let error { Text(error).foregroundStyle(POS.posTextDanger).font(.posControl) }
            HStack {
                Spacer()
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
                .disabled(name.isEmpty || name.count > 80 || ids.isEmpty)
            }
        }.padding(POS.posSpace24).frame(maxWidth: .infinity, maxHeight: .infinity).disabled(shelf.cardsLoading)
    }
}
