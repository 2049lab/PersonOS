import SwiftUI

/// Show precisely the text and identifiers carried by an item. Compact summaries
/// can omit a duplicate heading, the expanded view must preserve it.
struct ExcerptText: View {
    let item: LinkedItem

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !item.text.isEmpty {
                Text(verbatim: item.text).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(String(localized: "无正文")).foregroundStyle(.secondary)
            }
            Text(verbatim: item.kind + " · " + item.id)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The receipt holds no text to replay. Ask the owner store to verify the current
/// excerpt on each expansion, and discard the result as soon as this view closes.
struct VerifiedExcerpt: View {
    let fetch: () async throws -> LinkedItem
    @State private var item: LinkedItem?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let item {
                Label(String(localized: "与授权时一致"), systemImage: "checkmark.circle")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: item.source + " · " + Date(timeIntervalSince1970: item.created)
                    .formatted(date: .abbreviated, time: .shortened))
                    .font(.caption).foregroundStyle(.secondary)
                ExcerptText(item: item)
            } else if let failure {
                Text(verbatim: failure).foregroundStyle(.secondary)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            do {
                let result = try await fetch()
                if !Task.isCancelled { item = result }
            } catch {
                if !Task.isCancelled { failure = (error as? LinkFailure)?.reason ?? String(localized: "暂时无法核对，请稍后重试。") }
            }
        }
    }
}
