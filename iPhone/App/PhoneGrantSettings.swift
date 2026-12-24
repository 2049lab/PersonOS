import SwiftUI

struct PhoneGrantSettings: View {
    @Environment(PhoneSession.self) private var session

    var body: some View {
        if let mac = session.mac {
            Section {
                NavigationLink {
                    PhoneGrantList(mac: mac).id(session.device)
                } label: {
                    Label("Mac 限时授权", systemImage: "clock.badge.checkmark")
                }
            }
        }
    }
}

struct PhoneGrantList: View {
    let mac: LinkedMac
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var grants: [LinkedGrant] = []
    @State private var confirmation: LinkedGrant?
    @State private var message: String?
    @State private var busy = false
    @State private var now = Date()

    var body: some View {
        let valid = grants.filter { $0.expires > now.timeIntervalSince1970 }
        List {
            if let message {
                Text(verbatim: message).font(.callout).foregroundStyle(.secondary)
            }
            if valid.isEmpty && !busy && message == nil {
                ContentUnavailableView("暂无限时授权", systemImage: "checkmark.shield",
                    description: Text("可在 Mac 上为可信应用设置。"))
            } else if !valid.isEmpty {
                Section {
                    ForEach(valid) { grant in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: grant.identity).font(.headline)
                            Text(verbatim: grant.purpose)
                            let scope = ItemScope(rawValue: grant.scope)?.name ?? grant.scope
                            let term = grant.tag.map { "#" + $0 } ?? grant.query
                            Text(verbatim: [scope, term, "已选 \(grant.count) 条"].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.callout).foregroundStyle(.secondary)
                            HStack {
                                Text("到期时间 \(Date(timeIntervalSince1970: grant.expires), style: .time)")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Spacer()
                                Button("撤销", role: .destructive) { confirmation = grant }
                                    .buttonStyle(.borderless).disabled(busy)
                            }
                        }.padding(.vertical, 5)
                    }
                } footer: {
                    Text("撤销后，后续读取需要重新申请。已交付的内容无法收回。")
                }
            }
            if busy { ProgressView().frame(maxWidth: .infinity) }
        }
        .navigationTitle("Mac 限时授权").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("撤销这项授权？", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { item in
            Button("撤销", role: .destructive) { Task { await refresh(revoking: item.id) } }
        } message: { item in Text(verbatim: item.identity + " · " + item.purpose) }
        .refreshable { await refresh() }
        .onChange(of: session.device) { _, _ in dismiss() }
        .task {
            await refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                now = Date()
            }
        }
    }

    private func refresh(revoking id: String? = nil) async {
        guard !busy, session.mac?.key == mac.key, !session.closed else { return }
        busy = true
        defer { busy = false }
        do {
            if let id { try await mac.revokeGrant(id: id) }
            grants = try await mac.grants()
            message = nil
        } catch {
            grants = []
            message = id == nil ? error.localizedDescription : "未能确认撤销结果，请下拉刷新。"
        }
    }
}
