import AppKit
import SwiftUI

struct PlannerView: View {
    @ObservedObject var store: PlannerStore
    let filesAllowed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            section(.events, title: String(localized: "日历"), icon: "calendar")
            section(.reminders, title: String(localized: "提醒事项"), icon: "checklist")
            HStack(spacing: POS.posSpace12) {
                if store.busy { ProgressView().controlSize(.small) }
                Text(feedback).font(.posReading).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: POS.posSpace4)
                Button(String(localized: "立即同步")) { store.syncNow() }
                    .buttonStyle(POSChoice()).disabled(!filesAllowed || !store.enabled || store.busy)
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private var feedback: String {
        if !filesAllowed { return String(localized: "请先在「设置 → 访问权限」中打开「文件与录音」。") }
        if !store.status.isEmpty { return store.status }
        return store.enabled ? String(localized: "仅同步已勾选的项目") : String(localized: "尚未选择同步范围")
    }

    private func refresh() {
        guard filesAllowed, !store.busy else { return }
        store.refreshLists()
    }

    private func section(_ kind: PlannerKind, title: String, icon: String) -> some View {
        let selected = store.selections[kind] ?? []
        let lists = store.lists[kind] ?? []
        let authorized = store.authorized(kind)
        return POSFormGroup {
            POSFormRow(title: title, icon: icon) {
                if !selected.isEmpty {
                    Button(String(localized: "停止同步")) { store.select(kind, ids: []) }
                        .foregroundStyle(Color.hint).accessibilityLabel(String(localized: "停止同步\(title)"))
                }
                if !authorized {
                    Button(String(localized: "授权…")) { store.request(kind) }
                        .buttonStyle(POSChoice()).disabled(!filesAllowed || store.busy)
                        .accessibilityLabel(String(localized: "授权访问\(title)"))
                }
            }
            if authorized && filesAllowed {
                if lists.isEmpty {
                    Text(kind == .events ? String(localized: "没有可用的日历") : String(localized: "没有可用的提醒事项清单"))
                        .font(.posReading).foregroundStyle(Color.hint).padding(.vertical, POS.posSpace12)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(lists) { list in
                                Toggle(isOn: binding(kind, id: list.id)) {
                                    Text(list.name).font(.posReading).lineLimit(1).truncationMode(.middle)
                                }
                                .toggleStyle(.checkbox).frame(height: POS.posSpace32)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .help(list.name)
                            }
                        }
                    }
                    .frame(height: POS.posSpace32 * CGFloat(min(lists.count, 3)))
                    .scrollBounceBehavior(.basedOnSize).padding(.vertical, POS.posSpace8)
                }
            }
        }
    }

    private func binding(_ kind: PlannerKind, id: String) -> Binding<Bool> {
        Binding(get: {
            store.selections[kind]?.contains(id) == true
        }, set: { enabled in
            guard let ids = Self.updatedSelection(store.selections[kind] ?? [], lists: store.lists[kind] ?? [],
                                                  id: id, enabled: enabled) else { return }
            store.select(kind, ids: ids)
        })
    }

    static func updatedSelection(_ selected: Set<String>, lists: [PlannerCalendar], id: String, enabled: Bool) -> Set<String>? {
        // Reconcile only on an explicit edit. A temporarily unavailable list must
        // not clear the saved grant just because the picker refreshed.
        let available = Set(lists.map(\.id))
        guard available.contains(id) else { return nil }
        var ids = selected.intersection(available)
        if enabled { ids.insert(id) } else { ids.remove(id) }
        return ids
    }
}
