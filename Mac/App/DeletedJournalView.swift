import SwiftUI

struct JournalBinButton: View {
    @ObservedObject var m: PersonModel
    @State private var showing = false

    var body: some View {
        POSIconButton(symbol: "trash", label: String(localized: "最近删除")) { showing = true }
            .sheet(isPresented: $showing) { DeletedJournalView(m: m) }
    }
}

private struct DeletedJournalView: View {
    @ObservedObject var m: PersonModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [DeletedJournal]?
    @State private var problem: String?
    @State private var restoring = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(String(localized: "最近删除")).font(.title2.weight(.semibold))
                Spacer()
                Button(String(localized: "完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(String(localized: "手记保留 30 天，恢复后回到原来的日期。已同步手记会在两端恢复。"))
                .font(.callout).foregroundStyle(.secondary)
            Divider()
            if let problem { Text(verbatim: problem).foregroundStyle(.red) }
            if let entries, !entries.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(entries) { entry in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(verbatim: entry.record.text.isEmpty ? entry.record.attachment : entry.record.text)
                                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                    Text(String(localized: "\(entry.expires.formatted(date: .abbreviated, time: .shortened)) 到期"))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Button(String(localized: "恢复")) { restore(entry) }.disabled(restoring)
                            }
                            Divider()
                        }
                    }
                }
            } else {
                VStack(spacing: 12) {
                    if entries == nil && problem == nil { ProgressView() }
                    else if problem == nil {
                        Image(systemName: "trash").font(.system(size: 30))
                        Text(String(localized: "没有最近删除的手记"))
                    }
                }.foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(22).frame(width: 490, height: 428)
        .task(id: m.revision) {
            while !Task.isCancelled {
                do { entries = try await m.local.deletedJournals() }
                catch { problem = error.localizedDescription }
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func restore(_ entry: DeletedJournal) {
        restoring = true
        problem = nil
        Task {
            defer { restoring = false }
            do {
                try await m.local.restoreJournal(entry.id, deletedAt: entry.deletedAt)
                entries?.removeAll { $0.id == entry.id }
                m.reload()
                m.notify(String(localized: "手记已恢复"))
            } catch { problem = error.localizedDescription }
        }
    }
}
