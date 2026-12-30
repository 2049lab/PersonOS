import AppKit
import SwiftUI

/// An explicitly opened reader owns a single native window for the lifetime of this command.
@MainActor final class NodeLibraryWindow: NSObject, NSApplicationDelegate {
    static func run(reader: LibraryReader, id: String?) async throws {
        // Running a nested event loop on a suspended main-queue job starves UI tasks.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            RunLoop.main.perform {
                MainActor.assumeIsolated {
                    NodeLibraryWindow().present(reader: reader, id: id)
                    done.resume()
                }
            }
        }
    }

    private func present(reader: LibraryReader, id: String?) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        app.delegate = self
        let menu = NSMenu()
        for (title, commands) in [
            ("PersonOS", [(String(localized: "退出 PersonOS"), "terminate:", "q")]),
            (String(localized: "文件"), [(String(localized: "关闭窗口"), "performClose:", "w")]),
            (String(localized: "编辑"), [(String(localized: "剪切"), "cut:", "x"), (String(localized: "复制"), "copy:", "c"), (String(localized: "粘贴"), "paste:", "v"), (String(localized: "全选"), "selectAll:", "a")])
        ] {
            let section = NSMenu(title: title)
            for (name, action, key) in commands {
                section.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
            }
            let entry = NSMenuItem()
            entry.submenu = section
            menu.addItem(entry)
        }
        app.mainMenu = menu
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: id == nil ? 1020 : 760, height: 740),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = String(localized: "PersonOS · 资料库")
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentMinSize = NSSize(width: id == nil ? 680 : 410, height: 380)
        window.contentView = NSHostingView(rootView: LibraryBrowser(reader: reader, directID: id))
        window.center()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        withExtendedLifetime((self, window)) { app.run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

private struct LibraryBrowser: View {
    let reader: LibraryReader
    let directID: String?
    private let pageSize = 20
    private let originals = ["all", "web", "file", "session", "audio", "note"]
    private let excerpts = ["memory", "library", "knowledge", "media", "matter", "goal", "person", "day"]
    @State private var scope = "all"
    @State private var query = ""
    @State private var offset = 0
    @State private var selection: String?
    @State private var results = [LinkedItem]()
    @State private var searching = false
    @State private var issue = ""
    @State private var retry = 0

    var body: some View {
        HSplitView {
            if directID == nil {
                sidebar.frame(minWidth: 235, idealWidth: 294, maxWidth: 420)
                    .background(.background.secondary)
            }
            Group {
                if let id = directID ?? selection, originals.contains(scope) {
                    LibraryDetail(reader: reader, id: id, query: query).id(id)
                } else if let hit = results.first(where: { $0.id == selection }) {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(hit.displayTitle).font(.title2.weight(.semibold)).lineLimit(3).textSelection(.enabled)
                            Text(String(localized: "摘录 · \(DesktopLabels.source(hit.source))")).font(.callout).foregroundStyle(.secondary)
                        }.padding(18)
                        Divider()
                        LibraryText(text: hit.text).id(hit.id)
                    }
                } else {
                    ContentUnavailableView(String(localized: "选择要阅读的资料"), systemImage: "book")
                }
            }.frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(String(localized: "搜索资料或 #标签"), text: $query).textFieldStyle(.plain)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(String(localized: "清除搜索"))
                    }
                }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Picker(String(localized: "范围"), selection: $scope) {
                        ForEach(originals, id: \.self) { key in
                            Text(ContextScope(rawValue: key)?.settingsTitle ?? key).tag(key)
                        }
                        Section(String(localized: "可读摘录")) {
                            ForEach(excerpts, id: \.self) { key in
                                let title = key == "media" ? String(localized: "图库") : String(localized: "知识")
                                Text(ContextScope(rawValue: key)?.settingsTitle ?? title).tag(key)
                            }
                        }
                    }.labelsHidden().fixedSize()
                    Spacer()
                    Button { retry += 1 } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless).help(String(localized: "刷新")).keyboardShortcut("r")
                }
            }.padding(14)
            Divider()
            Group {
                if searching { ProgressView().controlSize(.small) }
                else if !issue.isEmpty {
                    ContentUnavailableView(String(localized: "无法读取"), systemImage: "exclamationmark.circle", description: Text(issue))
                } else if results.isEmpty {
                    ContentUnavailableView(String(localized: "没有匹配的资料"), systemImage: "magnifyingglass")
                } else {
                    List(selection: $selection) {
                        ForEach(results.prefix(pageSize)) { hit in
                            VStack(alignment: .leading, spacing: 5) {
                                Text(hit.displayTitle).font(.headline).lineLimit(2)
                                HStack {
                                    Text(hit.source).lineLimit(1)
                                    Spacer()
                                    Text(Date(timeIntervalSince1970: hit.created), style: .date)
                                }.font(.caption).foregroundStyle(.secondary)
                            }.padding(.vertical, 6).tag(hit.id)
                        }
                    }.listStyle(.sidebar).scrollContentBackground(.hidden)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button { offset -= pageSize } label: { Image(systemName: "chevron.left") }
                    .disabled(offset == 0 || searching).help(String(localized: "上一页"))
                Spacer()
                Text(String(localized: "第 \(String(offset / pageSize + 1)) 页")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button { offset += pageSize } label: { Image(systemName: "chevron.right") }
                    .disabled(results.count <= pageSize || searching).help(String(localized: "下一页"))
            }.buttonStyle(.borderless).padding(12)
        }
        .onChange(of: query) { offset = 0 }
        .onChange(of: scope) { offset = 0 }
        .task(id: [scope, query, String(offset), String(retry)]) {
            searching = true
            issue = ""
            selection = nil
            results = []
            do {
                if !query.isEmpty { try await Task.sleep(for: .milliseconds(240)) }
                let page = try await reader.search(scope: scope, term: query, limit: pageSize + 1, offset: offset)
                try Task.checkCancellation()
                results = page
            } catch {
                if Task.isCancelled { return }
                issue = error.localizedDescription
            }
            searching = false
        }
    }
}

private struct LibraryDetail: View {
    let reader: LibraryReader
    let id: String
    let query: String
    @State private var item: LibraryItem?
    @State private var text = ""
    @State private var failure = ""
    @State private var retry = 0
    @State private var saving = false
    @State private var exportIssue = ""

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                heading(item)
                Divider()
                if item.article != nil {
                    ArticleReader(text: text, query: query).id(item.stamp)
                } else if !text.isEmpty {
                    LibraryText(text: text).id(item.stamp)
                } else {
                    ContentUnavailableView(item.attachment?.name ?? String(localized: "正文为空"), systemImage: "doc")
                }
            } else if !failure.isEmpty {
                ContentUnavailableView {
                    Label(String(localized: "读取失败"), systemImage: "exclamationmark.circle")
                } description: { Text(failure) } actions: {
                    Button(String(localized: "重新读取")) { retry += 1 }
                }
            } else { ProgressView().controlSize(.small) }
        }
        .task(id: retry) {
            failure = ""
            do {
                let value = try await reader.item(id)
                try Task.checkCancellation()
                let body = try await (value.article == nil ? reader.text(value) : reader.article(value))
                try Task.checkCancellation()
                text = body
                item = value
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
        .alert(String(localized: "无法导出"), isPresented: Binding(get: { !exportIssue.isEmpty }, set: { _ in exportIssue = "" })) {
            Button(String(localized: "好")) { exportIssue = "" }
        } message: { Text(exportIssue) }
    }

    private func heading(_ item: LibraryItem) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(item.source).lineLimit(1)
                Text(Date(timeIntervalSince1970: item.eventTime), style: .date)
                Spacer()
                if let raw = item.url, let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased()),
                   url.host?.isEmpty == false, url.user == nil, url.password == nil {
                    Link(destination: url) {
                        Image(systemName: "arrow.up.right.square")
                    }.help(String(localized: "打开原文") + " · " + (url.host ?? "")).accessibilityLabel(String(localized: "打开原文"))
                }
                if let attachment = item.attachment {
                    if saving { ProgressView().controlSize(.small) }
                    Button { export(item, name: attachment.name) } label: {
                        Label(String(localized: "导出原件"), systemImage: "square.and.arrow.up")
                    }.disabled(saving).help(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))
                }
            }.font(.callout).foregroundStyle(.secondary)
            Text(item.title).font(.title2.weight(.semibold)).lineLimit(3).textSelection(.enabled)
            if let article = item.article {
                HStack {
                    Text(article.author).lineLimit(1)
                    Text(String(article.published.prefix(10)))
                    Spacer()
                    if article.count > 0 { Text(String(localized: "离线配图 \(article.offline.formatted()) / \(article.count.formatted())")) }
                }.font(.caption).foregroundStyle(.secondary)
            }
            if !item.tags.isEmpty {
                Text(item.tags.map { "#" + $0 }.joined(separator: "  ")).lineLimit(2).foregroundStyle(.secondary)
            }
            if !item.note.isEmpty {
                ScrollView { Text(item.note).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 78).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.horizontal, 22).padding(.vertical, 16)
    }

    private func export(_ item: LibraryItem, name: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (name as NSString).lastPathComponent
        panel.message = String(localized: "选择新的文件名，已有文件会保留。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        saving = true
        Task {
            defer { saving = false }
            do { try await reader.export(item, to: url) }
            catch { exportIssue = error.localizedDescription }
        }
    }
}

/// TextKit lays out long transcripts lazily and keeps native selection and Find.
private struct LibraryText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTextView.scrollableTextView()
        if let content = view.documentView as? NSTextView {
            content.isEditable = false
            content.isRichText = false
            content.usesFindBar = true
            content.textContainerInset = NSSize(width: 18, height: 18)
            content.font = .systemFont(ofSize: 15)
            content.string = text
        }
        return view
    }
    func updateNSView(_ view: NSScrollView, context: Context) {}
}
