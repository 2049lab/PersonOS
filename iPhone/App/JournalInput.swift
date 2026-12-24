import SwiftUI

/// A draft belongs to PhoneGate. Folding the input or switching tools never commits it.
struct JournalInput: View {
    @Environment(PhoneNavigation.self) private var navigation
    @Environment(PhoneSession.self) private var session
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var draft: String
    @FocusState private var focused: Bool
    @State private var selection: TextSelection?
    @State private var failure: String?
    @State private var expanded = false
    let saved: () -> Void

    private var empty: Bool { draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        // Preserve both the first responder and the glass surface while the keyboard moves.
        VStack(alignment: .leading, spacing: 0) {
            if let failure, expanded {
                Text(failure).font(.footnote).foregroundStyle(.red).padding(12)
            }
            field
                .padding(.horizontal, expanded ? 16 : 46)
                .padding(.top, expanded ? 8 : 0)
                .padding(.bottom, expanded ? 46 : 0)
                .overlay(alignment: .bottom) { controls }
        }
        .modifier(EntryGlass(radius: 22))
        .padding(.horizontal, expanded ? 11 : 22)
        .background {
            Color.phoneCanvas.padding(.bottom, -10)
                .overlay(alignment: .top) {
                    LinearGradient(colors: [.clear, .phoneCanvas], startPoint: .top, endPoint: .bottom)
                        .frame(height: 36).offset(y: -36)
                }
                .opacity(expanded ? 1 : 0).allowsHitTesting(false)
        }
        .onChange(of: focused) { _, next in navigation.composing = next }
        .onChange(of: navigation.composing, initial: true) { _, next in
            if next != focused { focused = next }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.32)) {
                expanded = next
            }
        }
        .task(id: navigation.composing) {
            guard navigation.composing else { return }
            await session.refreshTags()
        }
    }

    private var field: some View {
        TextField("", text: $draft, selection: $selection, axis: .vertical)
            .focused($focused)
            .lineLimit(1...(expanded ? 6 : 1))
            .font(.body)
            .frame(maxWidth: .infinity, minHeight: expanded ? 32 : 44)
            .clipped()
            .opacity(expanded ? 1 : 0)
            .accessibilityLabel("手记内容")
            .accessibilityHidden(!expanded)
            .overlay {
                Text(verbatim: draft.isEmpty ? "随手记一笔" : draft)
                    .font(.callout).lineLimit(1)
                    .foregroundStyle(draft.isEmpty ? Color.secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .opacity(draft.isEmpty || !expanded ? 1 : 0)
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
            .overlay {
                if !expanded {
                    Button { focused = true } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain).accessibilityLabel(draft.isEmpty ? "记一条手记" : "继续编辑手记")
                }
            }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            Menu {
                if session.syncsNotes && !empty {
                    Button("仅存到此 iPhone", systemImage: "iphone") { save(localOnly: true) }
                }
                Button("添加照片或文件", systemImage: "paperclip") {
                    focused = false
                    navigation.present(.attachment)
                }
                Button("全屏编辑", systemImage: "arrow.up.left.and.arrow.down.right") {
                    navigation.present(.editor)
                    focused = false
                }
                Button("浏览标签", systemImage: "tag") { focused = false; navigation.present(.tags) }
                Button("搜索记录", systemImage: "magnifyingglass") { focused = false; navigation.open(.search("")) }
            } label: {
                Image(systemName: "plus").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("更多记录操作")
            TagKeyboard(paths: session.tagPaths, text: $draft, selection: $selection) { focused = true }
                .opacity(expanded ? 1 : 0).allowsHitTesting(expanded).accessibilityHidden(!expanded)
            Button {
                if !expanded { focused = true }
                else if empty { focused = false }
                else { save() }
            } label: {
                ZStack {
                    Image(systemName: "square.and.pencil").opacity(expanded ? 0 : 1)
                    Image(systemName: empty ? "chevron.down" : "arrow.up.circle.fill")
                        .font(empty ? .body.weight(.medium) : .system(size: 34))
                        .opacity(expanded ? 1 : 0)
                }
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel(!expanded ? "展开输入栏" : empty ? "收起输入栏" : session.syncsNotes ? "保存并同步手记" : "保存到此 iPhone")
        }
        .buttonStyle(.plain).padding(.horizontal, expanded ? 7 : 1)
    }

    private func save(localOnly: Bool = false) {
        do {
            try session.save(draft, localOnly: localOnly)
            draft = ""
            selection = nil
            failure = nil
            navigation.composing = false
            saved()
        } catch { failure = error.localizedDescription }
    }
}
