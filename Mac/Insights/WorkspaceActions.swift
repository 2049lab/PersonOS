import SwiftUI

struct WorkspaceActions: View {
    let m: PersonModel

    var body: some View {
        Button { m.openActions() } label: {
            Image(systemName: "bubble.left")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.ink.opacity(0.8))
                .frame(width: 36, height: 36)
                .background(.white, in: Circle())
                .overlay(Circle().strokeBorder(Color.line, lineWidth: 0.7))
                .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("提问")
        .help("提问  ⌘ K")
        .padding(16)
    }
}

/// Both entry points use the same window. No web view is created until a question is sent.
struct QuickSurface: View {
    @ObservedObject var m: PersonModel
    @ObservedObject var desk: PicoDesk
    let availableHeight: CGFloat
    let resize: (CGFloat) -> Void
    private var recording: Bool { m.actionPanel == .record }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                tab("记录", selected: recording) { m.actionPanel = .record }
                tab("提问", selected: !recording) { m.openActions() }
                if !recording && m.actionPanel != .closed {
                    Spacer()
                    QuestionLibraryMenu(desk: desk).padding(.trailing, 16)
                }
            }
            .padding(.leading, 10).padding(.top, 10)
            if recording {
                Composer(m: m, quick: true) { m.actionPanel = .closed }
            } else if m.actionPanel != .closed {
                InsightsChatView(m: m, file: m.answers, memory: m.memory, desk: desk,
                                 maxReplyHeight: max(120, min(390, availableHeight - 280)))
                    .environmentObject(m.replies)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.line, lineWidth: 0.6))
        .foregroundStyle(Color.ink).buttonStyle(.plain).tint(Color.iris)
        .preferredColorScheme(.light)
        .alert("允许读取 \(desk.permission?.app.name ?? "")？",
               isPresented: Binding(get: { desk.permission != nil }, set: { _ in }),
               presenting: desk.permission) { _ in
            Button("仅本轮允许") { desk.resolveRead(true) }
            Button("本次提问期间允许") { desk.resolveRead(true, remember: true) }
            Button("不允许", role: .cancel) { desk.resolveRead(false) }
        } message: { request in
            Text(request.message)
        }
    }

    private func tab(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(name).font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Color.ink : Color.muted)
                .padding(.horizontal, 10).frame(height: 26)
                .background(selected ? Color.soft : Color.clear, in: Capsule())
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A question's knowledge scope is independent of the book open in the reader.
private struct QuestionLibraryMenu: View {
    @ObservedObject var desk: PicoDesk
    @State private var choices: [KristalLibrary.Choice] = []
    @State private var unavailable = false

    var body: some View {
        Menu {
            option(nil)
            Divider()
            ForEach(choices) { option($0) }
            if unavailable { Text("知识库目录暂不可用") }
        } label: {
            Label(desk.knowledgeChoice?.name ?? "知识库", systemImage: "books.vertical")
                .font(.posControl).lineLimit(1)
                .foregroundStyle(desk.knowledgeChoice == nil ? Color.muted : POS.posTextAccent)
        }
        .menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 220, alignment: .trailing)
        .accessibilityLabel("提问范围，" + (desk.knowledgeChoice?.name ?? "自动"))
        .help("自动按需查询个人资料。选库后只检索该库，匹配摘录随提问发送给当前模型。")
        .disabled(desk.pending != nil)
        .task {
            do {
                choices = try await KristalLibrary.read(.init(action: "library_choices")).choices ?? []
                unavailable = false
            } catch { unavailable = true }
        }
    }

    private func option(_ book: KristalLibrary.Choice?) -> some View {
        Button { desk.chooseKnowledge(book) } label: {
            let title = book?.name ?? "自动"
            if desk.knowledgeChoice?.id == book?.id {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }
}
