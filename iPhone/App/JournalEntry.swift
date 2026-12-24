import SwiftUI

struct JournalEntry: View {
    enum Status {
        case queued, conflict, sensitive, macPending, macConflict

        var symbol: String {
            switch self {
            case .macPending: "arrow.triangle.2.circlepath"
            case .macConflict: "exclamationmark.triangle"
            case .queued: "icloud.and.arrow.up"
            case .conflict: "exclamationmark.icloud"
            case .sensitive: "lock.fill"
            }
        }

        var title: String {
            switch self {
            case .macPending: "等待同步到 Mac"
            case .macConflict: "两端的手记都已修改"
            case .queued: "待同步"
            case .conflict: "有同步冲突"
            case .sensitive: "敏感资料"
            }
        }
    }

    let row: JournalRow
    let memory: Bool
    let showCategory: Bool
    let status: Status?
    let open: () -> Void
    let filter: (String) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var scheme
    @State private var expanded = false
    @State private var naturalHeight = CGFloat.zero
    @State private var compactHeight = CGFloat.zero
    @State private var editing: HandNote?
    @State private var draft = ""

    private var linkTint: Color {
        scheme == .dark ? Color(red: 0.56, green: 0.74, blue: 1) : Color(red: 0.20, green: 0.37, blue: 0.69)
    }

    var body: some View {
        let preview = row.presentation(expanded: expanded)
        VStack(alignment: .leading, spacing: 0) {
            if memory {
                memoryContent(preview)
            } else {
                feedContent(preview)
            }
            if !preview.paths.isEmpty && (!memory || preview.heading.isEmpty) { tags(preview.paths) }
            if !memory {
                ForEach(preview.links.prefix(expanded ? 8 : 2)) { link in
                    JournalLinkView(link: link).padding(.top, 8)
                }
            }
            if let note = row.local, let attachment = note.attachment {
                JournalMedia(note: note, attachment: attachment)
                    .padding(.top, preview.paths.isEmpty ? 10 : 4)
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, memory ? 16 : 8)
        .padding(.bottom, memory ? 16 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(scheme == .dark ? Color(white: 0.125) : .white,
                    in: RoundedRectangle(cornerRadius: memory ? 15 : 18, style: .continuous))
        .sheet(item: $editing) { NoteComposer(draft: $draft, original: $0) }
    }

    private func memoryContent(_ preview: JournalPreview) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 8) {
                if !preview.heading.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: preview.heading)
                            .font(.title3.weight(.semibold)).lineSpacing(4).lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let status { statusIcon(status) }
                        else if showCategory, let category = row.categoryLabel, !textSize.isAccessibilitySize {
                            Text(verbatim: category).foregroundStyle(.secondary).font(.subheadline).fixedSize()
                        }
                    }
                }
                if !preview.summary.isEmpty { excerpt(preview.summary) }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
    }

    @ViewBuilder private func feedContent(_ preview: JournalPreview) -> some View {
        let named = row.conversation != nil || (!preview.heading.isEmpty && !preview.summary.isEmpty)
            || (row.item.kind == "library" && !row.item.title.isEmpty)
        let title = named ? preview.heading : row.feedSource
        let body = named ? preview.summary : preview.heading
        header(title)
        if let chat = row.conversation {
            chatLines(chat)
        } else {
            if !body.isEmpty {
                Button(action: open) {
                    if body == "[图片]", row.item.kind == "library" {
                        Label("图片", systemImage: "photo").foregroundStyle(.secondary).font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        excerpt(body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                            .contentShape(Rectangle())
                    }
                }
            }
            if expanded || preview.clipped || preview.links.count > 2 || naturalHeight > compactHeight + 1 {
                disclosure("展开")
            }
        }
    }

    private func disclosure(_ title: String) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) { expanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: expanded ? "收起" : title).font(.subheadline)
                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2.weight(.semibold))
            }
            .frame(minWidth: 55, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.secondary)
        .padding(.bottom, -12)
    }

    @ViewBuilder private func chatLines(_ chat: JournalConversation) -> some View {
        let lines = expanded ? chat.expandedPreview : chat.preview
        let named = lines.contains { $0.speaker != nil } || lines.allSatisfy(\.mine)
        let showNames = named && !lines.contains { $0.displayName.count > 5 } && !textSize.isAccessibilitySize
        Button(action: open) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: expanded ? 9 : 6) {
                ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                    let previous = index > 0 ? lines[index - 1] : nil
                    let repeated = previous?.speaker == line.speaker && previous?.mine == line.mine
                    let name = line.displayName
                    GridRow(alignment: .firstTextBaseline) {
                        if showNames {
                            Text(verbatim: repeated ? "" : name)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(line.mine ? linkTint : Color.primary.opacity(0.62))
                                .lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: 78, alignment: .leading)
                                .fixedSize(horizontal: true, vertical: true)
                        }
                        let inline = !showNames && !name.isEmpty && !repeated
                        let label = Text(verbatim: inline ? name + "  " : "")
                            .foregroundColor(line.mine ? linkTint : .secondary).font(.callout.weight(.medium))
                        let icon = line.symbol.map { Text(Image(systemName: $0)) + Text("  ") } ?? Text("")
                        (label + icon + Text(verbatim: line.text))
                            .font(line.isProse ? .body : .subheadline)
                            .foregroundStyle(line.isProse ? Color.primary.opacity(0.86) : Color.secondary)
                            .lineSpacing(3).lineLimit(expanded ? 4 : lines.count == 1 ? 3 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([name, line.text].filter { !$0.isEmpty }.joined(separator: "，"))
                }
            }
            .padding(.top, 5).contentShape(Rectangle())
        }
        if chat.excerpt || chat.expandedPreview.count > chat.preview.count || chat.preview.contains(where: { $0.text.count > 28 }) {
            HStack {
                disclosure(chat.excerpt ? "消息节选" : chat.messages.count == 1 ? "展开" : "\(chat.messages.count) 条消息")
                if expanded && chat.hasMore {
                    Spacer()
                    Button("查看对话", action: open).font(.subheadline).foregroundStyle(linkTint)
                        .frame(minHeight: 44).padding(.bottom, -12)
                }
            }
        }
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 3) {
            Button(action: open) {
                HStack(spacing: 9) {
                    JournalSourceIcon(row: row)
                    Text(verbatim: title)
                        .font(.body.weight(.semibold)).foregroundStyle(.primary)
                        .lineLimit(textSize.isAccessibilitySize ? 3 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let status { statusIcon(status) }
                    if let seconds = row.item.durationSeconds, seconds.isFinite, seconds > 0, seconds < 3_600_000 {
                        Text(verbatim: String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !row.feedTime.isEmpty {
                        Text(verbatim: row.feedTime).font(.subheadline).monospacedDigit()
                            .foregroundStyle(.secondary).fixedSize()
                    }
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            Menu {
                Button("查看详情", systemImage: "doc.text.magnifyingglass", action: open)
                if let note = row.local {
                    Button("编辑手记", systemImage: "pencil") {
                        draft = note.text
                        editing = note
                    }
                }
                if !row.item.text.isEmpty && (row.level ?? 0) < 2 {
                    Button("复制文字", systemImage: "doc.on.doc") {
                        UIPasteboard.general.setItems([["public.utf8-plain-text": row.item.text]], options: [.localOnly: true])
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }.foregroundStyle(.secondary).accessibilityLabel("更多操作").padding(.trailing, -12)
        }
    }

    private func statusIcon(_ status: Status) -> some View {
        Image(systemName: status.symbol).font(.subheadline)
            .foregroundStyle(status == .conflict || status == .macConflict ? Color.personAccent : .secondary)
            .accessibilityLabel(status.title)
    }

    @ViewBuilder private func excerpt(_ text: String) -> some View {
        let prose = Text(verbatim: text)
            .font(.body).lineSpacing(4)
            .foregroundStyle(.primary.opacity(memory ? 0.74 : 0.90))
        if memory {
            Text(verbatim: text.split(whereSeparator: \.isNewline).prefix(2).joined(separator: "  "))
                .font(.body).lineSpacing(4).foregroundStyle(.primary.opacity(0.74)).lineLimit(2)
        } else if expanded {
            prose.fixedSize(horizontal: false, vertical: true)
        } else {
            // Measure one line beyond the fold so small phones and Dynamic Type get a working affordance.
            prose.lineLimit(3).fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { compactHeight = $0 }
                .background {
                    prose.lineLimit(4).fixedSize(horizontal: false, vertical: true).hidden()
                        .accessibilityHidden(true)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { naturalHeight = $0 }
                }
        }
    }

    private func tags(_ paths: [String]) -> some View {
        let limit = textSize.isAccessibilitySize ? 1 : 3
        return HStack(spacing: 8) {
            ForEach(paths.prefix(limit), id: \.self) { path in
                Button { if memory { open() } else { filter(path) } } label: {
                    Text(verbatim: "#" + path)
                        .font(.subheadline).lineLimit(1).truncationMode(.middle)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(linkTint.opacity(0.085), in: RoundedRectangle(cornerRadius: 6))
                        .frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel((memory ? "查看记忆 " : "筛选标签 ") + path)
            }
            if paths.count > limit {
                Button("+\(paths.count - limit)", action: open).font(.subheadline)
                    .accessibilityLabel("查看所有标签")
            }
        }
        .foregroundStyle(linkTint)
        .padding(.top, 3)
    }
}
