import SwiftUI

private struct GoogleGrantLink: View {
    var body: some View {
        Link(destination: URL(string: "https://myaccount.google.com/connections")!) {
            Label(String(localized: "管理 Google 授权"), systemImage: "arrow.up.right.square")
        }.font(.posControl).foregroundStyle(Color.iris)
    }
}

/// Only the preview step can submit the reviewed selection to the store.
struct ConnectedPanel: View {
    let source: ConnectedSource
    @ObservedObject var store: ConnectedStore
    private let openedFromPicker: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [ConnectedChoice]?
    @State private var selection = ConnectedSelection()
    @State private var preview: Review?
    @State private var failure: ConnectedFailure?
    @State private var confirmDisconnect = false
    @State private var work: Task<Void, Never>?
    @State private var operation: Operation?

    private enum Operation { case load, preview, connect, sync, disconnect }
    private struct Review {
        let selection: ConnectedSelection
        let batch: ConnectedBatch
    }
    private var connected: Bool { store.isConnected(source) }
    private var busy: Bool { operation != nil || store.isBusy(source) }
    private var writing: Bool { operation == .connect || operation == .sync || operation == .disconnect }

    init(source: ConnectedSource, store: ConnectedStore, initialChoices: [ConnectedChoice]? = nil) {
        self.source = source
        self.store = store
        openedFromPicker = initialChoices != nil
        if let initialChoices {
            _choices = State(initialValue: initialChoices)
            let previous = store.isConnected(source) ? store.selection(source) : ConnectedSelection()
            _selection = State(initialValue: Self.initialSelection(source, rows: initialChoices, previous: previous))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            header
            if store.needsCleanup(source) {
                Text(store.status(source)).fixedSize(horizontal: false, vertical: true)
                GoogleGrantLink()
            } else if let choices, let preview {
                ConnectedPanelPreview(batch: preview.batch, choices: choices.filter { preview.selection.ids.contains($0.id) },
                                      options: optionNames(preview.selection))
            } else if let choices {
                picker(choices).disabled(busy)
            } else {
                overview
            }
            if let failure {
                Text(failure.message).foregroundStyle(POS.posTextWarning)
                    .font(.posControl).fixedSize(horizontal: false, vertical: true)
                if let url = failure.settings {
                    Link(String(localized: "打开设置"), destination: url)
                        .font(.posControl).foregroundStyle(Color.iris)
                }
            }
            if !store.needsCleanup(source) && operation == .load && store.canReopen(source) {
                HStack(spacing: POS.posSpace12) {
                    Text(String(localized: "请在浏览器中完成授权。")).font(.posControl).foregroundStyle(Color.hint)
                    Spacer(minLength: 0)
                    Button(String(localized: "取消")) { closePicker() }
                        .buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                    Button(String(localized: "重新打开")) {
                        failure = store.reopen(source) ? nil : ConnectedFailure(String(localized: "无法打开默认浏览器。请检查浏览器设置。"))
                    }
                        .buttonStyle(POSChoice(primary: true))
                }
            } else {
                actions
            }
        }
        .padding(POS.posSpace24).frame(width: 540)
        .font(.posReading).background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
        .interactiveDismissDisabled(writing)
        .onDisappear { closePicker() }
        .onChange(of: selection) { _, current in
            if preview?.selection != current { preview = nil }
            if choices != nil { failure = nil }
        }
        .alert(String(localized: "断开与 \(source.name) 的连接？"), isPresented: $confirmDisconnect) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "断开连接"), role: .destructive) { run(.disconnect) }
        } message: {
            Text(String(localized: "停止在这台 Mac 上同步，保留已保存的记录。"))
        }
    }

    private var header: some View {
        HStack(spacing: POS.posSpace12) {
            source.icon(size: POS.posSpace40)
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                Text(source.name).font(.posPage).accessibilityAddTraits(.isHeader)
                if store.needsCleanup(source) {
                    Text(String(localized: "待清理本机授权")).foregroundStyle(POS.posTextWarning)
                } else if preview != nil {
                    Text(String(localized: "同步预览")).foregroundStyle(Color.hint)
                } else if choices != nil {
                    Text(String(localized: "选择同步范围")).foregroundStyle(Color.hint)
                } else if connected {
                    Text(String(localized: "已连接")).foregroundStyle(POS.posTextSuccess)
                }
            }.font(.posControl)
            Spacer()
            if busy {
                ProgressView().controlSize(.small)
            } else if let choices, !choices.isEmpty && preview == nil {
                POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新目录")) { run(.load) }
            }
            POSIconButton(symbol: "xmark", label: String(localized: "关闭")) { dismiss() }
                .keyboardShortcut(connected && choices == nil && operation != .load ? .cancelAction : nil)
                .disabled(writing)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(source.summary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if connected {
                HubSheetContent(limit: 208) {
                    ConnectedPanelSummary(choices: store.selectedChoices(source), options: optionNames(store.selection(source)))
                }
                let status = store.status(source)
                if failure == nil {
                    if !status.isEmpty {
                        Text(status).font(.posControl).foregroundStyle(Color.hint)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let settings = store.settings(source) {
                        Link(String(localized: "打开设置"), destination: settings)
                            .font(.posControl).foregroundStyle(Color.iris)
                    }
                }
                if source.google { GoogleGrantLink() }
            } else {
                Text(String(localized: "授权后选择同步范围，预览并确认后才会保存记录。"))
                    .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private func picker(_ choices: [ConnectedChoice]) -> some View {
        if choices.isEmpty {
            Text(String(localized: "没有可选项目，请检查账号和访问权限。"))
                .foregroundStyle(Color.hint).padding(.vertical, POS.posSpace16)
        } else {
            if openedFromPicker && !connected {
                Text(source.summary).font(.posControl).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ConnectedPanelPicker(choices: choices, source: source, selection: $selection.ids)
            if !source.options.isEmpty {
                VStack(spacing: POS.posSpace8) {
                    Rule()
                    ForEach(source.options, id: \.key) { option in
                        Toggle(option.title, isOn: Binding(get: {
                            selection.options.contains(option.key)
                        }, set: { enabled in
                            if enabled { selection.options.insert(option.key) }
                            else { selection.options.remove(option.key) }
                        })).toggleStyle(.switch).controlSize(.small)
                    }
                }
            }
        }
    }

    private func optionNames(_ selection: ConnectedSelection) -> [String] {
        source.options.filter { selection.options.contains($0.key) }.map(\.title)
    }

    private var actions: some View {
        HStack(spacing: POS.posSpace12) {
            if connected && choices == nil {
                Button(String(localized: "断开连接")) { confirmDisconnect = true }
                    .buttonStyle(.plain).font(.posControl).foregroundStyle(POS.posTextDanger)
                    .disabled(busy)
            }
            Spacer(minLength: 0)
            if store.needsCleanup(source) {
                Button(String(localized: "关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(writing)
                Button(String(localized: "重试清理")) { run(.disconnect) }
                    .buttonStyle(POSChoice(primary: true)).disabled(busy)
            } else if let review = preview {
                Button(String(localized: "上一步")) { preview = nil; failure = nil }
                    .keyboardShortcut(.cancelAction).disabled(busy)
                Button(String(localized: "确认同步")) { run(.connect) }
                    .buttonStyle(POSChoice(primary: true)).disabled(busy || selection != review.selection)
            } else if let choices {
                Button(String(localized: "取消")) {
                    if openedFromPicker && !connected { dismiss() } else { closePicker() }
                }
                    .keyboardShortcut(.cancelAction).disabled(writing)
                if choices.isEmpty {
                    Button(String(localized: "重新载入")) { run(.load) }
                        .buttonStyle(POSChoice(primary: true)).disabled(busy)
                } else {
                    Button(String(localized: "预览")) { run(.preview) }
                        .buttonStyle(POSChoice(primary: true)).disabled(selection.ids.isEmpty || busy)
                }
            } else if connected {
                Button(String(localized: "修改范围")) { run(.load) }.disabled(busy)
                Button(String(localized: "立即同步")) { run(.sync) }
                    .buttonStyle(POSChoice(primary: true)).disabled(busy)
            } else {
                Button(String(localized: "取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(failure == nil ? String(localized: "授权并选择") : String(localized: "重试")) { run(.load) }
                    .buttonStyle(POSChoice(primary: true)).disabled(busy)
            }
        }.buttonStyle(POSChoice())
    }

    private func closePicker() {
        work?.cancel()
        store.closePicker(source)
        reset()
    }

    private func reset() {
        choices = nil
        preview = nil
        selection = ConnectedSelection()
        failure = nil
    }

    private func run(_ action: Operation) {
        guard !busy else { return }
        let requested = selection
        operation = action
        failure = nil
        work = Task {
            defer { operation = nil; work = nil }
            do {
                try Task.checkCancellation()
                switch action {
                case .load:
                    let rows = try await store.choices(source)
                    try Task.checkCancellation()
                    failure = nil
                    let previous = choices == nil && connected ? store.selection(source) : requested
                    selection = Self.initialSelection(source, rows: rows, previous: previous)
                    choices = rows
                case .preview:
                    guard !requested.ids.isEmpty else { return }
                    let batch = try await store.preview(source, selection: requested)
                    try Task.checkCancellation()
                    guard selection == requested else { return }
                    preview = Review(selection: requested, batch: batch)
                case .connect:
                    guard let preview, preview.selection == selection else { return }
                    try await store.connect(source, selection: preview.selection)
                    try Task.checkCancellation()
                    store.closePicker(source)
                    reset()
                case .sync:
                    await store.syncNow(source)
                case .disconnect:
                    try await store.disconnect(source)
                    try Task.checkCancellation()
                    dismiss()
                }
            } catch {
                guard !Task.isCancelled else { return }
                if action == .load {
                    store.closePicker(source)
                    reset()
                }
                failure = error as? ConnectedFailure ?? ConnectedFailure(String(localized: "本次读取未完成，请稍后重试。"))
            }
        }
    }

    static func initialSelection(_ source: ConnectedSource, rows: [ConnectedChoice],
                                 previous: ConnectedSelection) -> ConnectedSelection {
        let ids = Set(rows.map(\.id))
        var selection = previous
        selection.options.formIntersection(source.options.map(\.key))
        if !selection.ids.isSubset(of: ids) || selection.ids.count > source.limit {
            selection = ConnectedSelection()
        }
        if source == .drive || (source == .gmail && rows.count == 1)
            || (source == .tasks && rows.count == 1 && previous.ids.isEmpty) {
            selection.ids = ids.count <= source.limit ? ids : []
        }
        return selection
    }
}
