import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
struct Composer: View {
    @ObservedObject var m: PersonModel
    let quick: Bool
    let close: () -> Void

    static var hasDraft: Bool { DraftStore.hasNewDraft }

    var body: some View {
        let prior = quick ? nil : m.editor
        RecordSurface(m: m, quick: quick, prior: prior, close: close)
            .id(quick ? "quick" : prior?.id ?? "new")
    }
}

private struct RecordDraft: Codable {
    var text: String
    var external: URL?
    var pasted: String?
    var removeAttachment: Bool?
}

@MainActor
private final class DraftStore: ObservableObject {
    private static var directory: URL { Library.support.appendingPathComponent("Drafts", isDirectory: true) }
    static var hasNewDraft: Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("new.json").path)
    }
    private let folder = DraftStore.directory
    private let original: String
    private let url: URL
    @Published var value: RecordDraft
    @Published var issue = ""
    @Published var saving = false
    private var unreadable = false

    init(quick: Bool, prior: Capture?) {
        original = prior?.text ?? ""
        let key = quick ? "quick" : prior.map { Library.hash($0.id) } ?? "new"
        url = folder.appendingPathComponent(key + ".json")
        value = RecordDraft(text: original)
        if FileManager.default.fileExists(atPath: url.path) {
            do {
                value = try JSONDecoder().decode(RecordDraft.self, from: Data(contentsOf: url))
            } catch {
                unreadable = true
                issue = String(localized: "无法读取之前的草稿，原文件已保留。")
            }
        }
    }

    var file: URL? {
        if let image = value.pasted { return Library.url(image, under: folder) }
        guard let external = value.external, external.isFileURL else { return nil }
        return external
    }
    var modified: Bool { value.text != original || value.external != nil || value.pasted != nil || value.removeAttachment == true }

    private func prepare() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                              attributes: [.posixPermissions: 0o700])
    }

    private func removePasted(_ name: String?) {
        guard let name, name.hasSuffix(".png"), UUID(uuidString: String(name.dropLast(4))) != nil,
              let image = Library.url(name, under: folder) else { return }
        try? FileManager.default.removeItem(at: image)
    }

    private func persist(_ next: RecordDraft) {
        let old = value.pasted
        value = next
        guard !unreadable else { return }
        do {
            if modified {
                try prepare()
                try JSONEncoder().encode(value).write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            if old != value.pasted { removePasted(old) }
            issue = ""
        } catch {
            issue = String(localized: "草稿未能保存。\(error.localizedDescription)")
        }
    }

    func replaceText(_ text: String) {
        guard text != value.text, !saving else { return }
        var next = value
        next.text = text
        persist(next)
    }
    func attach(_ file: URL?) {
        guard !saving else { return }
        if let file, !file.isFileURL || (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) != true {
            issue = String(localized: "请选择一个普通文件。")
            return
        }
        persist(RecordDraft(text: value.text, external: file))
    }
    func pasteImage(_ data: Data) {
        guard !saving else { return }
        do {
            try prepare()
            let name = UUID().uuidString + ".png"
            try data.write(to: folder.appendingPathComponent(name), options: .atomic)
            persist(RecordDraft(text: value.text, pasted: name))
        } catch { issue = String(localized: "图片未能保存。\(error.localizedDescription)") }
    }
    func detach() { persist(RecordDraft(text: value.text, removeAttachment: true)) }
    func clear() { persist(RecordDraft(text: original)) }
}

@MainActor
struct RecordSurface: View {
    @ObservedObject var m: PersonModel
    let quick: Bool
    let prior: Capture?
    let close: () -> Void
    var finished: ((Event) -> Void)?
    @State private var detaching = false
    @StateObject private var draft: DraftStore
    @StateObject private var tagInput = TagInput()
    @State private var tagLoadFailed = false
    @State private var picking = false
    @State private var discard = false
    @State private var editing = false
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var fileType: UTType = .item

    init(m: PersonModel, quick: Bool, prior: Capture?, close: @escaping () -> Void, finished: ((Event) -> Void)? = nil) {
        self.finished = finished
        self.m = m
        self.quick = quick
        self.prior = prior
        self.close = close
        _draft = StateObject(wrappedValue: DraftStore(quick: quick, prior: prior))
    }

    private var previousFile: Bool { prior?.attachment.isEmpty == false && draft.value.removeAttachment != true }
    private var canSave: Bool {
        !draft.saving && (!draft.value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          draft.file != nil || previousFile)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if !quick && prior != nil {
                HStack(spacing: POS.posSpace8) {
                    Text(String(localized: "编辑手记")).font(.posControl)
                    Spacer()
                    POSIconButton(symbol: "xmark", label: String(localized: "收起  Esc"), run: leave)
                }
            }
            if quick {
                QuickField(text: draft.value.text, placeholder: String(localized: "记点什么…"), tagInput: tagInput,
                           enabled: !draft.saving, canSubmit: canSave, change: draft.replaceText,
                           attach: draft.attach, pasteImage: draft.pasteImage, submit: save, leave: leave,
                           switchMode: { m.openSearch() })
                    .contextMenu {
                        Button(String(localized: "选择附件…")) { fileType = .item; picking = true }
                        if draft.modified { Button(String(localized: "舍弃草稿")) { discard = true } }
                        if m.localAccess.phone.paired {
                            Button(String(localized: "保存但不与 iPhone 同步")) { commit(localOnly: true) }.disabled(!canSave)
                        }
                    }
            } else {
                RecordEditor(text: draft.value.text, placeholder: String(localized: "现在的想法是…"),
                             enabled: !draft.saving, tagInput: tagInput,
                             focus: m.composeFocus, autofocus: finished != nil,
                             focusChanged: { editing = $0 },
                             attach: draft.attach, pasteImage: draft.pasteImage, change: draft.replaceText,
                             save: save, leave: leave)
                .frame(height: finished != nil ? 168 : editing || draft.modified || prior != nil ? 96 : 38)
                .padding(.horizontal, 5)
            }
            if let prefix = tagInput.fragment {
                tagChoices(prefix)
                    .task(id: m.revision) {
                        do {
                            let paths = try await SQL.retryRead { try await m.local.tagDirectory().map(\.path) }
                            try Task.checkCancellation()
                            tagInput.paths = paths
                            tagLoadFailed = false
                        } catch {
                            guard !Task.isCancelled, !(error is CancellationError) else { return }
                            tagInput.paths = []
                            tagLoadFailed = true
                            if !quick, let offline = error as? ArchiveUnavailable { m.archiveIssue = offline.localizedDescription }
                        }
                    }
                    .onDisappear { tagInput.paths = []; tagLoadFailed = false }
            }
            if draft.file != nil || previousFile {
                attachment
            } else if draft.value.removeAttachment == true {
                Button { draft.attach(nil) } label: {
                    Label(String(localized: "恢复附件"), systemImage: "arrow.uturn.backward")
                }.buttonStyle(POSChoice()).disabled(draft.saving)
            }
            if !draft.issue.isEmpty {
                Text(draft.issue).font(.posBody).foregroundStyle(POS.posTextDanger).lineLimit(2)
            } else if tagLoadFailed && (quick || m.archiveIssue == nil) {
                HStack {
                    Text(String(localized: "暂时无法读取标签。")).font(.posBody).foregroundStyle(.secondary)
                    Button(String(localized: "重新载入")) { m.reload() }.buttonStyle(.link)
                }
            }
            if !quick {
                HStack(spacing: POS.posSpace4) {
                    POSIconButton(symbol: "number", label: String(localized: "添加标签  #项目/进展")) { tagInput.insertMark() }
                    POSIconButton(symbol: "photo", label: String(localized: "选择图片")) {
                        fileType = .image
                        picking = true
                    }
                    POSIconButton(symbol: "paperclip", label: String(localized: "选择附件")) {
                        fileType = .item
                        picking = true
                    }
                    if draft.modified {
                        POSIconButton(symbol: "trash", label: String(localized: "舍弃草稿")) { discard = true }
                    }
                    Spacer()
                    if prior == nil {
                        POSIconButton(symbol: "chevron.up", label: String(localized: "收起  Esc"), run: leave)
                    }
                    if draft.saving { ProgressView().controlSize(.small) }
                    if prior != nil {
                        Button(String(localized: "保存修改"), action: save).buttonStyle(POSChoice(primary: true)).disabled(!canSave)
                    } else {
                        POSSubmit(label: String(localized: "保存记录"), available: canSave, run: save)
                            .contextMenu {
                                if m.localAccess.phone.paired {
                                    Button(String(localized: "保存但不与 iPhone 同步"), systemImage: "desktopcomputer") { commit(localOnly: true) }
                                        .disabled(!canSave)
                                }
                            }
                    }
                }.disabled(draft.saving)
            }
        }
        .padding(.horizontal, quick ? 18 : POS.posSpace12)
        .padding(.top, quick ? 10 : POS.posSpace16).padding(.bottom, POS.posSpace12)
        .modifier(RecordChrome(quick: quick, editing: editing))
        .animation(reduce ? nil : .smooth(duration: 0.2), value: editing)
        .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .onExitCommand(perform: leave)
        .fileImporter(isPresented: $picking, allowedContentTypes: [fileType]) { result in
            do { draft.attach(try result.get()) }
            catch { if (error as NSError).code != NSUserCancelledError { draft.issue = error.localizedDescription } }
        }
        .sheet(isPresented: $discard) {
            POSConfirmation(title: String(localized: "舍弃这份草稿？"), message: String(localized: "已保存的原件会保留。"), action: String(localized: "舍弃草稿")) {
                draft.clear()
            }
        }
        .sheet(isPresented: $detaching) {
            POSConfirmation(title: String(localized: "移除这个附件？"), message: String(localized: "保存修改后，附件会从手记中移除，原文件保留。"), action: String(localized: "移除")) {
                draft.detach()
            }
        }
    }

    private func tagChoices(_ prefix: String) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if !prefix.isEmpty && !prefix.hasSuffix("/") {
                    Button(String(localized: "添加下级  /")) { tagInput.complete(prefix, child: true) }.buttonStyle(POSChoice())
                }
                if tagInput.choices.isEmpty {
                    Text(prefix.isEmpty ? String(localized: "输入标签，使用 / 创建下级标签") : String(localized: "空格结束标签"))
                        .font(.posMeta).foregroundStyle(Color.muted)
                }
                ForEach(tagInput.choices, id: \.self) { path in
                    Button("#" + path) { tagInput.complete(path) }
                        .buttonStyle(POSChoice()).help(String(localized: "按 Tab 补全首个标签"))
                }
            }
        }.scrollIndicators(.hidden).frame(height: 34)
    }

    private var attachment: some View {
        HStack(spacing: 9) {
            if let prior, draft.file == nil, Event(prior).isImage {
                PreviewImage(event: Event(prior)).frame(width: 28, height: 28).clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: draft.value.pasted != nil ? "photo" : "paperclip")
            }
            Text(draft.value.pasted != nil ? String(localized: "粘贴的图片") : (draft.file?.lastPathComponent ?? String(localized: "原有附件")))
                .lineLimit(1).truncationMode(.middle)
            Button {
                if draft.file != nil { draft.attach(nil) } else { detaching = true }
            } label: {
                Image(systemName: "xmark.circle.fill").frame(width: POS.posSizeBadge, height: POS.posSizeBadge)
            }.help(previousFile && draft.file != nil ? String(localized: "恢复原有附件") : String(localized: "移除附件")).disabled(draft.saving)
        }.font(.posMeta).foregroundStyle(Color.iris).padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color.lavender, in: Capsule())
    }
    private func leave() {
        guard !draft.saving, !picking, !discard, !detaching else { return }
        close()
    }
    private func save() { commit(localOnly: false) }

    private func commit(localOnly: Bool) {
        guard canSave, !picking, !discard, !detaching else { return }
        let text = draft.value.text
        let file = draft.file
        if (draft.value.external != nil || draft.value.pasted != nil) && file == nil {
            draft.issue = String(localized: "附件不可用，请重新选择。")
            return
        }
        draft.saving = true
        Task { @MainActor in
            do {
                let event = try await m.local.save(text, file: file, prior: prior,
                                                   removeAttachment: draft.value.removeAttachment == true, syncJournal: !localOnly)
                draft.clear()
                draft.saving = false
                if let finished {
                    finished(event)
                } else if quick {
                    m.reload()
                    close()
                } else {
                    m.saved(event)
                    close()
                }
            } catch {
                draft.saving = false
                draft.issue = String(localized: "保存失败。\(error.localizedDescription)")
            }
        }
    }
}

private struct RecordChrome: ViewModifier {
    let quick, editing: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if quick { content } else { content.posEditor(focused: editing) }
    }
}

/// The same native text system handles typing and input methods in both modes.
struct QuickField: View {
    let text: String
    let placeholder: String
    fileprivate var tagInput: TagInput? = nil
    var enabled = true
    let canSubmit: Bool
    var navigate: ((Int) -> Void)?
    var focus: Int
    let change: (String) -> Void
    var attach: (URL?) -> Void = { _ in }
    var pasteImage: (Data) -> Void = { _ in }
    let submit: () -> Void
    let leave: () -> Void
    let switchMode: (() -> Void)?
    @State private var height: CGFloat = 23

    init(text: String, placeholder: String, enabled: Bool = true, canSubmit: Bool, focus: Int = 0,
         navigate: ((Int) -> Void)? = nil,
         change: @escaping (String) -> Void, submit: @escaping () -> Void,
         leave: @escaping () -> Void, switchMode: (() -> Void)? = nil) {
        self.text = text
        self.placeholder = placeholder
        self.enabled = enabled
        self.canSubmit = canSubmit
        self.navigate = navigate
        self.focus = focus
        self.change = change
        self.submit = submit
        self.leave = leave
        self.switchMode = switchMode
    }

    fileprivate init(text: String, placeholder: String, tagInput: TagInput, enabled: Bool, canSubmit: Bool,
                     change: @escaping (String) -> Void, attach: @escaping (URL?) -> Void,
                     pasteImage: @escaping (Data) -> Void, submit: @escaping () -> Void,
                     leave: @escaping () -> Void, switchMode: @escaping () -> Void) {
        self.init(text: text, placeholder: placeholder, enabled: enabled, canSubmit: canSubmit,
                  change: change, submit: submit, leave: leave, switchMode: switchMode)
        self.tagInput = tagInput
        self.attach = attach
        self.pasteImage = pasteImage
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            RecordEditor(text: text, placeholder: placeholder, enabled: enabled, tagInput: tagInput,
                         focus: focus, autofocus: true, focusChanged: { _ in },
                         attach: attach, pasteImage: pasteImage, change: change,
                         save: { if canSubmit { submit() } }, leave: leave,
                         switchMode: switchMode, navigate: navigate, resized: { height = $0 })
            .frame(height: height).padding(.vertical, 4)
            if tagInput != nil && canSubmit {
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 28).foregroundStyle(.white)
                        .background(Color.iris, in: Circle())
                }.accessibilityLabel(String(localized: "保存记录")).help(String(localized: "保存记录  ⌘↩"))
            }
        }
    }
}

/// Hold a weak reference to the actual field so the quick panel and the timeline
/// can both edit at their own insertion point, including after tapping a suggestion.
@MainActor
private final class TagInput: ObservableObject {
    weak var editor: RecordTextView?
    @Published var paths = [String]()
    @Published private(set) var fragment: String?
    private var replacement: NSRange?

    var choices: [String] {
        guard let fragment else { return [] }
        return Array(ContextTags.suggestions(for: fragment, paths: paths).prefix(8))
    }

    func update(_ view: RecordTextView) {
        guard !view.hasMarkedText() else { return }
        let caret = view.selectedRange(), raw = view.string as NSString
        guard caret.length == 0, caret.location <= raw.length else { clear(); return }
        let start = max(0, caret.location - 260)
        let preceding = raw.substring(with: NSRange(location: start, length: caret.location - start))
        guard let prefix = ContextTags.fragment(in: preceding) else { clear(); return }
        let length = prefix.utf16.count + 1
        replacement = NSRange(location: caret.location - length, length: length)
        if fragment != prefix { fragment = prefix }
    }

    func clear() {
        replacement = nil
        if fragment != nil { fragment = nil }
    }

    func insertMark() {
        guard let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        let before = (editor.string as NSString).substring(to: range.location)
        let leading = before.last.map { !$0.isWhitespace } ?? false
        editor.window?.makeFirstResponder(editor)
        editor.insertText(leading ? " #" : "#", replacementRange: range)
    }

    func complete(_ path: String, child: Bool = false) {
        guard let editor, let range = replacement, !editor.hasMarkedText(),
              NSMaxRange(range) <= editor.string.utf16.count else { return }
        guard editor.selectedRange() == NSRange(location: NSMaxRange(range), length: 0) else { return }
        let edit = ContextTags.completion(in: editor.string, replacing: range, with: path + (child ? "/" : ""))
        editor.window?.makeFirstResponder(editor)
        editor.insertText(edit.replacement, replacementRange: edit.range)
    }

    func highlight(_ view: RecordTextView) {
        guard let layout = view.layoutManager, !view.hasMarkedText() else { return }
        let whole = NSRange(location: 0, length: view.string.utf16.count)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: whole)
        for occurrence in ContextTags.occurrences(in: view.string) {
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor(Color.iris), forCharacterRange: occurrence.range)
        }
    }
}

/// Commit the responder change before a popover can save and restore the editor.
/// Dispatch the original event normally so the first click still activates its target.
final class WorkspaceWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        Composer.endEditingOutsideText(event, in: self)
        super.sendEvent(event)
    }
}

extension Composer {
    static func endEditingOutsideText(_ event: NSEvent, in window: NSWindow) {
        guard event.type == .leftMouseDown, let editor = window.firstResponder as? RecordTextView,
              editor.owner?.tagInput != nil else { return }
        guard !editor.visibleRect.contains(editor.convert(event.locationInWindow, from: nil)) else { return }
        window.makeFirstResponder(nil)
    }
}

@MainActor
private final class RecordTextView: NSTextView {
    var owner: RecordEditor? {
        didSet {
            if owner?.placeholder != oldValue?.placeholder { needsDisplay = true }
        }
    }

    // The input method owns marked text before the draft receives a committed edit.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), let placeholder = owner?.placeholder, let font else { return }
        var origin = textContainerOrigin
        origin.x += textContainer?.lineFragmentPadding ?? 0
        (placeholder as NSString).draw(at: origin, withAttributes: [
            .font: font, .foregroundColor: NSColor(Color.muted)
        ])
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let wasEmpty = self.string.isEmpty
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        if wasEmpty || self.string.isEmpty { needsDisplay = true }
    }

    override func didChangeText() {
        super.didChangeText()
        if string.isEmpty || owner?.text.isEmpty == true { needsDisplay = true }
    }

    var pendingFocus = false
    func focusWhenReady() {
        guard pendingFocus, window != nil else { return }
        pendingFocus = false
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            window.makeFirstResponder(self)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusWhenReady()
    }
    override func becomeFirstResponder() -> Bool {
        let success = super.becomeFirstResponder()
        if success { DispatchQueue.main.async { [weak self] in self?.owner?.focusChanged(true) } }
        return success
    }
    override func resignFirstResponder() -> Bool {
        let success = super.resignFirstResponder()
        if success { DispatchQueue.main.async { [weak self] in self?.owner?.focusChanged(false) } }
        return success
    }
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if let owner, let switchMode = owner.switchMode, plain, !hasMarkedText(), string.isEmpty,
           owner.tagInput != nil, event.keyCode == 124 {
            if !event.isARepeat && owner.enabled { switchMode() }
        } else if let navigate = owner?.navigate, plain, !hasMarkedText(), event.keyCode == 125 || event.keyCode == 126 {
            navigate(event.keyCode == 125 ? 1 : -1)
        } else if let owner, owner.tagInput == nil, plain, !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76 {
            owner.save()
        } else if event.keyCode == 48 && !hasMarkedText(), !event.modifierFlags.contains(.shift),
           let option = owner?.tagInput?.choices.first {
            owner?.tagInput?.complete(option)
        } else if event.keyCode == 53 && !hasMarkedText(), owner?.tagInput?.fragment != nil {
            owner?.tagInput?.clear()
        } else if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.command) {
            if !hasMarkedText() { owner?.save() }
        } else if event.keyCode == 53 && !hasMarkedText() {
            window?.makeFirstResponder(nil)
            owner?.leave()
        } else if event.keyCode == 9 && event.modifierFlags.contains(.command) {
            paste(nil)
        } else { super.keyDown(with: event) }
    }
    // Plain-text NSTextView otherwise leaves Paste disabled for image-only clipboards.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .png, .tiff] + super.readablePasteboardTypes
    }
    override func readSelection(from board: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        guard let owner, owner.enabled else { return false }
        if owner.tagInput == nil { return super.readSelection(from: board, type: type) }
        guard [.fileURL, .png, .tiff].contains(type) else {
            return super.readSelection(from: board, type: type)
        }
        if let file = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first {
            owner.attach(file)
        } else if let png = board.data(forType: .png) {
            owner.pasteImage(png)
        } else if let data = board.data(forType: .tiff),
                  let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) {
            owner.pasteImage(png)
        } else {
            return false
        }
        return true
    }
}

@MainActor
private struct RecordEditor: NSViewRepresentable {
    let text: String
    let placeholder: String
    let enabled: Bool
    let tagInput: TagInput?
    let focus: Int
    let autofocus: Bool
    let focusChanged: (Bool) -> Void
    let attach: (URL?) -> Void
    let pasteImage: (Data) -> Void
    let change: (String) -> Void
    let save: () -> Void
    let leave: () -> Void
    var switchMode: (() -> Void)? = nil
    var navigate: ((Int) -> Void)? = nil
    var resized: ((CGFloat) -> Void)? = nil

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textDidChange(_ notification: Notification) {
            guard let edit = notification.object as? RecordTextView else { return }
            edit.owner?.change(edit.string)
            edit.owner?.tagInput?.highlight(edit)
            edit.owner?.tagInput?.update(edit)
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let edit = notification.object as? RecordTextView else { return }
            DispatchQueue.main.async { [weak edit] in
                if let edit { edit.owner?.tagInput?.update(edit) }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let edit = RecordTextView(frame: NSRect(x: 0, y: 0, width: 1, height: 24))
        edit.pendingFocus = autofocus || focus > 0
        edit.owner = self
        tagInput?.editor = edit
        edit.setAccessibilityLabel(tagInput == nil ? String(localized: "搜索本机原件") : String(localized: "手记正文"))
        edit.drawsBackground = false
        edit.delegate = context.coordinator
        edit.isRichText = false
        edit.allowsUndo = true
        edit.isAutomaticQuoteSubstitutionEnabled = false
        edit.isAutomaticDashSubstitutionEnabled = false
        edit.font = .systemFont(ofSize: switchMode == nil && navigate == nil ? POS.posFontReading : 17)
        edit.textColor = NSColor(Color.ink)
        edit.insertionPointColor = NSColor(Color.iris)
        edit.isVerticallyResizable = true
        edit.isHorizontallyResizable = false
        edit.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        edit.autoresizingMask = [.width]
        edit.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        edit.textContainer?.widthTracksTextView = true
        edit.textContainer?.lineFragmentPadding = 1
        edit.string = text
        edit.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        tagInput?.highlight(edit)
        scroll.documentView = edit
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let edit = scroll.documentView as? RecordTextView else { return }
        if focus > 0 && edit.owner?.focus != focus && !edit.hasMarkedText() {
            edit.pendingFocus = true
            if navigate != nil { edit.selectAll(nil) }
        }
        edit.owner = self
        edit.focusWhenReady()
        edit.isEditable = enabled
        if let resized {
            DispatchQueue.main.async { [weak edit] in
                guard let edit, edit.window != nil, let layout = edit.layoutManager,
                      let container = edit.textContainer else { return }
                layout.ensureLayout(for: container)
                let end = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentUsedRect.maxY)
                resized(min(144, max(23, ceil(end))))
            }
        }
        if edit.string != text && !edit.hasMarkedText() {
            edit.string = text
            edit.needsDisplay = true
            tagInput?.highlight(edit)
            edit.undoManager?.removeAllActions(withTarget: edit)
        }
    }
}
