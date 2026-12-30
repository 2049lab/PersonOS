import SwiftUI

/// A source mark identifies the capturing app, never a person or a group named after an app.
struct JournalSourceIcon: View {
    let row: JournalRow
    private static let marks: [String: UIImage] = {
        var marks = [String: UIImage]()
        for key in ["wechat", "sayver", "chatgpt", "codex", "openclaw", "opencode", "hermes", "dsh"] {
            if let path = Bundle.main.path(forResource: key, ofType: "png", inDirectory: "JournalIcons") {
                marks[key] = UIImage(contentsOfFile: path)
            }
        }
        return marks
    }()

    private var key: String {
        switch row.feedSource.lowercased() {
        case "微信", "wechat": "wechat"
        case "此 iphone", "手记": "note"
        default: row.feedSource.lowercased()
        }
    }

    private var fallback: (String, Color) {
        switch key {
        case "飞书", "feishu", "lark": ("bubble.left.and.bubble.right.fill", .blue)
        case "wechat": ("bubble.left.and.bubble.right.fill", .green)
        case "sayver": ("waveform", .purple)
        case "照片": ("photo.on.rectangle.angled", .blue)
        case "知识卡": ("square.stack.3d.up.fill", .indigo)
        case "课程": ("graduationcap.fill", .orange)
        case "icloud": ("icloud.fill", .blue)
        case "note": ("pencil.line", .orange)
        case _ where row.conversation != nil: ("bubble.left.and.bubble.right.fill", .blue)
        case _ where row.item.kind == "library": ("doc.text.fill", .indigo)
        default: (row.typeIcon ?? "square.and.pencil", .secondary)
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        ZStack {
            if let logo = Self.marks[key] {
                Color(uiColor: .systemBackground)
                Image(uiImage: logo).resizable().scaledToFit()
                    .padding(key == "wechat" ? -4 : (key == "sayver" ? 0 : 4))
            } else {
                let (symbol, tint) = fallback
                tint.opacity(0.10)
                Image(systemName: symbol).font(.system(size: 16, weight: .medium)).foregroundStyle(tint)
            }
        }
        .frame(width: 32, height: 32)
        .clipShape(shape)
        .overlay { shape.strokeBorder(.primary.opacity(0.07), lineWidth: 0.6) }
        .accessibilityLabel(row.feedSource)
    }
}

struct JournalDayTitle: View {
    let day: Date
    var body: some View {
        let title = day == .distantPast ? "日期未知" : PhoneDay.title(day)
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text(verbatim: title).font(.headline)
            if title == "今天" || title == "昨天" {
                Text(day, format: .dateTime.month().day().weekday(.abbreviated))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct JournalPlaceholderGroup: View {
    let group: JournalGroup
    let open: (JournalID) -> Void
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(group.members) { row in
                Button {
                    open(row.id)
                } label: {
                    HStack {
                        Text(verbatim: row.item.title).lineLimit(1)
                        Spacer()
                        Text(verbatim: row.feedTime).monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                    }
                    .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } label: {
            HStack(spacing: 10) {
                JournalSourceIcon(row: group.first)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: group.first.cameraPhoto ? "照片" : group.first.item.title).font(.body.weight(.semibold))
                    if group.first.cameraPhoto, let last = group.members.last {
                        let end = group.first.feedTime
                        Text(verbatim: last.feedTime == end ? end : "\(last.feedTime) – \(end)")
                            .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if !group.first.item.text.isEmpty {
                        Text(verbatim: group.first.item.text).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Text(verbatim: "\(group.members.count) " + (group.first.cameraPhoto ? "张" : "条"))
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
}
