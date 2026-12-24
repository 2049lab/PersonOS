import LocalAuthentication
import SwiftUI

struct NoteComposer: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: String
    var original: HandNote?
    var saved: (() -> Void)?
    @State private var error: String?

    var body: some View {
        ComposerSurface(draft: $draft, original: original, tags: session.tagPaths,
                        locked: false, busy: false, error: error, cancel: { dismiss() }) {
            do {
                try session.save(draft, replacing: original)
                draft = ""
                saved?()
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
        .task(id: session.device) { await session.refreshTags() }
    }
}

/// A blank, write-only entry point. No session, tag directory, shared container or paired device.
struct LockedComposer: View {
    @Environment(\.scenePhase) private var phase
    @Binding var draft: String
    let finish: (Bool) -> Void
    @State private var saving: LAContext?
    @State private var error: String?

    var body: some View {
        ComposerSurface(draft: $draft, original: nil, tags: [], locked: true,
                        busy: saving != nil, error: error, cancel: { finish(false) }, save: save)
            .onDisappear { invalidate() }
            .onChange(of: phase) { _, value in if value == .background { invalidate() } }
    }

    private func invalidate() {
        saving?.invalidate()
        saving = nil
    }

    private func save() {
        guard saving == nil, phase == .active else { return }
        let context = LAContext()
        let text = draft
        saving = context
        error = nil
        Task { @MainActor in
            defer { if saving === context { saving = nil } }
            do {
                guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "保存这条手记"),
                      context === saving, phase != .background, draft == text else { return }
                try NoteLibrary().capture(text, paired: try PairingKey().load())
                draft = ""
                finish(true)
            } catch {
                guard context === saving else { return }
                self.error = error is LAError ? "未验证身份，手记尚未保存。" : "保存失败，请检查本机存储后重试。"
            }
        }
    }
}

private struct ComposerSurface: View {
    @Binding var draft: String
    let original: HandNote?
    let tags: [String]
    let locked: Bool
    let busy: Bool
    let error: String?
    let cancel: () -> Void
    let save: () -> Void
    @Environment(\.scenePhase) private var phase
    @State private var didRequestFocus = false
    @FocusState private var focus: Bool
    @State private var selection: TextSelection?
    @State private var dropping = false

    private var changed: Bool { draft != (original?.text ?? "") }
    private var canSave: Bool {
        changed && !busy && (original?.attachment != nil || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 6) {
                if let error { Text(error).font(.subheadline).foregroundStyle(.red) }
                TextEditor(text: $draft, selection: $selection)
                    .font(.body).lineSpacing(4)
                    .autocorrectionDisabled(locked)
                    .scrollContentBackground(.hidden)
                    .focused($focus).disabled(busy)
                    .padding(.horizontal, -5)
                    .overlay(alignment: .topLeading) {
                        if draft.isEmpty {
                            Text("记下此刻的想法…").foregroundStyle(.secondary)
                                .padding(.top, 8).allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }.accessibilityLabel("手记内容")
                Divider()
                HStack(spacing: 10) {
                    TagKeyboard(paths: tags, text: $draft, selection: $selection) { focus = true }
                    if busy {
                        ProgressView().frame(width: 44, height: 44)
                    } else {
                        Button(action: save) {
                            Image(systemName: "arrow.up").font(.body.bold()).frame(width: 24, height: 30)
                        }
                        .phonePrimaryAction().disabled(!canSave)
                        .accessibilityLabel(locked ? "验证并保存" : "保存")
                    }
                }.disabled(busy)
            }
            .padding(.horizontal, 20).padding(.bottom, 8)
            .navigationTitle(original == nil ? "记一条" : "编辑手记")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") {
                        if changed { dropping = true } else { cancel() }
                    }.disabled(busy)
                }
                ToolbarItem(placement: .principal) {
                    Label(locked ? "验证后存到本机" : "仅此 iPhone", systemImage: locked ? "lock" : "iphone")
                        .labelStyle(.titleAndIcon).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .confirmationDialog(original == nil ? "舍弃这条手记？" : "舍弃这次修改？",
                                isPresented: $dropping, titleVisibility: .visible) {
                Button("舍弃", role: .destructive) { draft = ""; cancel() }
            }
            .interactiveDismissDisabled(changed || busy)
            .task(id: phase) {
                guard phase == .active, !didRequestFocus else { return }
                // The lock page can still be resigning its window when the editor first appears.
                do { try await Task.sleep(for: .milliseconds(140)) } catch { return }
                didRequestFocus = true
                focus = true
            }
        }
    }
}
