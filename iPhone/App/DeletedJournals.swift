import SwiftUI

struct DeletedJournals: View {
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if session.deleted.isEmpty {
                        ContentUnavailableView("没有最近删除的手记", systemImage: "trash")
                    }
                    ForEach(session.deleted) { note in
                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(verbatim: note.title).lineLimit(2)
                                if let stamp = note.deletedAt {
                                    let expiry = Date(timeIntervalSince1970: stamp + JournalChange.retention)
                                    Text(expiry.formatted(date: .abbreviated, time: .shortened) + " 到期")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if let peer = session.journalPeer, note.change(for: peer) != nil {
                                    Label("待同步", systemImage: "clock").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("恢复") {
                                do { try session.restore(note) }
                                catch { problem = error.localizedDescription }
                            }
                            .buttonStyle(.bordered).buttonBorderShape(.capsule)
                            .accessibilityLabel("恢复" + note.title)
                        }.padding(.vertical, 4)
                    }
                } footer: {
                    Text("手记保留 30 天，恢复后回到原来的日期。已同步手记会在两端恢复，附件保留在原设备。")
                }
                if let problem { Text(verbatim: problem).foregroundStyle(.red) }
            }
            .navigationTitle("最近删除")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
    }
}
