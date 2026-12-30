import SwiftUI

/// The same text shown in the preview is handed to the system share sheet, on explicit selection only.
struct ArchiveDiagnostics: View {
    @Environment(\.dismiss) private var dismiss
    @State private var report = ArchiveHealth.report()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "本机诊断")).font(.title2.weight(.semibold))
            Text(String(localized: "仅记录版本、时间、操作类型、故障类型和恢复结果。不含内容、标签、路径或账号。记录保存在这台 Mac 上，不会自动发送。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: report).font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12).frame(height: 190).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
            Text(String(localized: "最多显示最近 7 天的 20 条记录。分享前请检查上面的全部内容，并自行选择接收方。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(String(localized: "清除本机记录")) {
                    ArchiveHealth.clear()
                    report = ArchiveHealth.report()
                }
                Spacer()
                ShareLink(item: report) { Label(String(localized: "分享报告…"), systemImage: "square.and.arrow.up") }
                Button(String(localized: "完成")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 540)
    }
}

struct ArchiveRecoveryBar: View {
    @ObservedObject var model: PersonModel
    @State private var preview = false
    var body: some View {
        if let issue = model.archiveIssue {
            HStack(spacing: 12) {
                Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true)
                Button(String(localized: "重新载入")) {
                    model.archiveIssue = nil
                    model.reload()
                }
                Button(String(localized: "本机诊断")) { preview = true }
                Button {
                    model.archiveIssue = nil
                } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel(String(localized: "关闭"))
            }
            .buttonStyle(.bordered)
            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.08), radius: 8, y: 2)
            .padding(.horizontal, 16).padding(.bottom, 20)
            .sheet(isPresented: $preview) { ArchiveDiagnostics() }
        }
    }
}
