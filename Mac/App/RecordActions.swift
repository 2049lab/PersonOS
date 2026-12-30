import SwiftUI
import AppKit

// Only expose a user-selected export to other apps. A managed Blob can have multiple owners.
@MainActor
func exportOriginal(_ event: Event, model: PersonModel) {
    guard model.canPresent else { return }
    guard let source = event.url, let file = event.capture?.attachment else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = (file as NSString).lastPathComponent
    panel.prompt = String(localized: "导出")
    guard panel.runModal() == .OK, let target = panel.url else { return }
    let root = Library.kristal.resolvingSymlinksInPath().standardizedFileURL.path + "/"
    Task {
        do {
            try await Task.detached(priority: .userInitiated) {
                guard !target.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root) else {
                    throw LocalFailure(String(localized: "请选择 Kristal 原件库以外的位置。"))
                }
                try Data(contentsOf: source, options: .mappedIfSafe).write(to: target, options: .atomic)
            }.value
            if model.canPresent { NSWorkspace.shared.activateFileViewerSelecting([target]) }
        } catch { model.error = error.localizedDescription }
    }
}


/// Keep the action target stable even if the list refreshes while a sheet is open.
struct RecordActions: View {
    let m: PersonModel
    let event: Event
    var onImage = false
    @State private var menu = false
    @State private var editing: Event?
    @State private var deleting: Event?

    var body: some View {
        POSIconButton(symbol: "ellipsis", label: String(localized: "记录操作"), filled: onImage) { menu = true }
            .popover(isPresented: $menu, arrowEdge: .bottom) {
                VStack(spacing: POS.posSpace4) {
                    item(String(localized: "编辑"), symbol: "pencil") { loadEditor() }
                    if !event.media && !event.path.isEmpty {
                        item(String(localized: "导出文件…"), symbol: "square.and.arrow.up") { exportOriginal(event, model: m) }
                    }
                    if event.media || event.capture?.text.isEmpty == false || event.path.isEmpty {
                        item(String(localized: "复制"), symbol: "doc.on.doc") { copyRecord() }
                    }
                    Rule().padding(.horizontal, POS.posSpace8)
                    item(String(localized: "删除"), symbol: "trash", danger: true) { deleting = event }
                }
                .padding(POS.posSpace8).frame(width: 164).background(POS.posSurfacePaper)
            }
            .sheet(item: $editing) { target in
                if target.kind == .journal, let capture = target.capture {
                    RecordSurface(m: m, quick: false, prior: capture, close: { editing = nil }, finished: saved)
                        .frame(width: 520).padding(POS.posSpace16).background(POS.posSurfaceSubtle)
                } else {
                    RecordAnnotation(m: m, event: target, saved: saved)
                }
            }
            .sheet(item: $deleting) { target in
                POSConfirmation(title: target.kind == .journal ? String(localized: "移到最近删除？") : String(localized: "删除这条记录？"), subject: target.title,
                                message: consequence(target), action: target.kind == .journal ? String(localized: "移入") : String(localized: "删除")) {
                    try await m.local.remove(target.id)
                    if m.detail?.id == target.id { m.detail = nil }
                    if m.editor?.id == target.id { m.editor = nil }
                    m.reload()
                    m.notify(target.kind == .journal ? String(localized: "已移到最近删除") : String(localized: "已删除记录"))
                }
            }
    }

    private func consequence(_ target: Event) -> String {
        if target.kind == .journal {
            return String(localized: "已同步的手记也会从配对的 iPhone 移到「最近删除」。仅本机手记只在这里移除。30 天内可恢复手记和本机附件。")
        }
        if target.media { return String(localized: "从 PersonOS 移除，保留相册和本机文件。") }
        if target.kind == .session { return String(localized: "删除本机会话记录并停止自动导入这段会话，来源中的会话会保留。") }
        return String(localized: "从 PersonOS 删除这条记录，保留来源中的原件。")
    }
    private func item(_ name: String, symbol: String, danger: Bool = false, run: @escaping () -> Void) -> some View {
        Button {
            menu = false
            run()
        } label: {
            HStack(spacing: POS.posSpace12) {
                Image(systemName: symbol).frame(width: POS.posSpace16)
                Text(name)
                Spacer()
            }.font(.posControl).foregroundStyle(danger ? POS.posTextDanger : POS.posTextMain)
                .padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace36).posSelection(false)
        }.buttonStyle(.plain)
    }
    private func loadEditor() {
        Task {
            do {
                guard let full = try await m.local.one(event.id) else { throw LocalFailure(String(localized: "记录已移除")) }
                guard m.canPresent else { return }
                editing = full
            } catch { m.error = error.localizedDescription }
        }
    }
    private func copyRecord() {
        Task {
            do {
                guard let full = try await m.local.one(event.id) else { throw LocalFailure(String(localized: "记录已移除")) }
                guard m.canPresent else { return }
                let board = NSPasteboard.general
                board.clearContents()
                if full.media, let file = full.url {
                    guard board.writeObjects([file as NSURL]) else { throw LocalFailure(String(localized: "复制失败")) }
                } else {
                    let text = full.capture?.text ?? ""
                    guard board.setString(text.isEmpty ? full.title : text, forType: .string) else {
                        throw LocalFailure(String(localized: "复制失败"))
                    }
                }
                m.notify(String(localized: "已复制"))
            } catch { m.error = error.localizedDescription }
        }
    }
    private func saved(_ updated: Event) {
        editing = nil
        if m.detail?.id == updated.id {
            var refreshed = updated
            refreshed.viewingAttachment = m.detail?.viewingAttachment == true && updated.isImage
            m.detail = refreshed
        }
        m.reload()
        m.notify(String(localized: "修改已保存"))
    }
}

private struct RecordAnnotation: View {
    @ObservedObject var m: PersonModel
    let event: Event
    let saved: (Event) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title: String
    @State private var note: String
    @State private var working = false
    @State private var error = ""

    init(m: PersonModel, event: Event, saved: @escaping (Event) -> Void) {
        self.m = m
        self.event = event
        self.saved = saved
        _title = State(initialValue: event.title)
        _note = State(initialValue: event.capture?.note ?? event.mediaNote)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            Label(String(localized: "编辑记录"), systemImage: event.kind.icon).font(.posSection)
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                Text(String(localized: "标题")).foregroundStyle(POS.posTextSecond)
                TextField(String(localized: "标题"), text: $title)
                    .padding(POS.posSpace12).background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                Text(String(localized: "备注")).foregroundStyle(POS.posTextSecond)
                TextEditor(text: $note).scrollContentBackground(.hidden).scrollIndicators(.never)
                    .padding(POS.posSpace8).frame(height: 100)
                    .background(POS.posSurfaceSubtle, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
            }
            if !error.isEmpty { Text(error).foregroundStyle(POS.posTextDanger) }
            HStack {
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
                Button(String(localized: "保存修改")) {
                    working = true
                    Task {
                        do { saved(try await m.local.annotate(event.id, title: title, note: note)) }
                        catch { self.error = error.localizedDescription; working = false }
                    }
                }.buttonStyle(POSChoice(primary: true)).keyboardShortcut(.return, modifiers: .command)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .disabled(working).interactiveDismissDisabled(working)
        .textFieldStyle(.plain).font(.posBody).foregroundStyle(POS.posTextMain).tint(POS.posTextAccent)
        .padding(POS.posSpace24).frame(width: 432).background(POS.posSurfacePaper)
    }
}
