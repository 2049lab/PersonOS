import SwiftUI

struct AppleCalendarDetail: View {
    @ObservedObject var model: PersonModel
    let enabled: Bool
    @State private var access = "unknown"
    @State private var first = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var last = Date()
    @State private var plan: AppleCalendarImport.Preview?
    @State private var selection = Set<String>()
    @State private var work: Task<Void, Never>?
    @State private var notice = ""
    @State private var issue = ""

    private var source: AppleCalendarImport {
        AppleCalendarImport(store: model.local, unlocked: { [weak model] in model?.canPresent == true })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text("macOS 要求完整访问权限才能读取日程。每次可预览最多 90 天内开始的日程，仅保存勾选项的标题、所属日历和时间。不会修改日历或自动同步。")
                .font(.posControl).foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
            POSFormGroup {
                POSFormRow(title: "日历访问", icon: "calendar") {
                    Text(AppleCalendarAccess.label(access)).foregroundStyle(Color.hint)
                    if access == "notDetermined" || access == "writeOnly" {
                        Button("授权访问") { authorize() }.buttonStyle(POSChoice(primary: true))
                            .disabled(!enabled || work != nil)
                    }
                    if access != "notDetermined" {
                        Button("系统设置") {
                            if !AppleCalendarAccess.openSettings() {
                                issue = "请打开「系统设置 → 隐私与安全性 → 日历」查看权限。"
                            }
                        }.buttonStyle(POSChoice())
                    }
                }
            }
            if !enabled {
                Text("请先在「授权 → 访问权限」开启「文件与录音」。").font(.posControl)
            } else if access == "fullAccess" {
                rangeControls
                if let plan { preview(plan) }
            } else if access != "notDetermined" {
                HStack {
                    Text("在「隐私与安全性 → 日历」中允许完全访问。").font(.posControl)
                    Spacer()
                    Button("重新检查") { refresh() }.buttonStyle(POSChoice())
                }
            }
            if work != nil { ProgressView().controlSize(.small) }
            if !issue.isEmpty || !notice.isEmpty {
                Text(issue.isEmpty ? notice : issue).font(.posControl)
                    .foregroundStyle(issue.isEmpty ? Color.hint : POS.posTextDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("也可以在「导入 → 日历」中选择导出的 ICS 文件。")
                .font(.posMeta).foregroundStyle(Color.muted)
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onChange(of: first) { clear() }
        .onChange(of: last) { clear() }
        .onChange(of: enabled) { clear() }
        .onDisappear { clear() }
    }

    private var rangeControls: some View {
        HStack {
            DatePicker("从", selection: $first, displayedComponents: .date)
            DatePicker("至", selection: $last, displayedComponents: .date)
            Spacer()
            Button("预览日程") { load() }.buttonStyle(POSChoice(primary: plan == nil))
        }
        .datePickerStyle(.field).fixedSize(horizontal: false, vertical: true)
        .disabled(work != nil).font(.posControl)
    }

    private func preview(_ plan: AppleCalendarImport.Preview) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if !plan.rows.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: POS.posSpace12) {
                        ForEach(plan.rows) { row in
                            Toggle(isOn: Binding(get: { selection.contains(row.id) }, set: { on in
                                if on { selection.insert(row.id) } else { selection.remove(row.id) }
                            })) {
                                VStack(alignment: .leading, spacing: POS.posSpace4) {
                                    Text((row.version == nil ? "" : "更新 · ") + row.event.title)
                                        .lineLimit(1).help(row.event.title)
                                    Text(row.event.calendar + " · " + row.event.when)
                                        .font(.posMeta).foregroundStyle(Color.hint).lineLimit(2)
                                }
                            }.toggleStyle(.checkbox)
                        }
                    }.padding(.vertical, POS.posSpace4)
                }.frame(height: min(190, CGFloat(plan.rows.count) * 58))
            }
            HStack {
                Text(plan.rows.isEmpty && plan.duplicates == 0 ? "该日期范围内没有日程。" :
                     "可选 \(plan.rows.count) 项 · 已跳过 \(plan.duplicates) 项重复日程")
                    .font(.posControl).foregroundStyle(Color.hint)
                Spacer()
                if !plan.rows.isEmpty {
                    Button("导入所选 \(selection.count) 项") { save(plan) }
                        .buttonStyle(POSChoice(primary: true)).disabled(selection.isEmpty)
                }
            }
        }.disabled(work != nil)
    }

    private func clear() {
        work?.cancel()
        work = nil
        plan = nil
        selection.removeAll()
        notice = ""
        issue = ""
    }

    private func refresh() {
        access = AppleCalendarAccess.status()
        if access != "fullAccess" {
            plan = nil
            selection.removeAll()
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard model.canPresent, enabled, work == nil else { return }
        issue = ""
        notice = ""
        work = Task { @MainActor in
            do {
                try Task.checkCancellation()
                guard model.canPresent else { throw CancellationError() }
                try await action()
            } catch {
                if !Task.isCancelled, model.canPresent {
                    issue = (error as? LocalFailure)?.message ?? "操作未完成，请核对日历权限后重试。"
                }
            }
            guard !Task.isCancelled else { return }
            guard model.canPresent else { clear(); return }
            refresh()
            work = nil
        }
    }

    private func authorize() {
        perform { _ = try await AppleCalendarAccess.request() }
    }

    private func load() {
        clear()
        perform {
            let range = try AppleCalendarImport.range(from: first, through: last)
            let preview = try await source.preview(range)
            try Task.checkCancellation()
            plan = preview
        }
    }

    private func save(_ preview: AppleCalendarImport.Preview) {
        let selected = selection
        perform {
            defer {
                if model.canPresent { model.reload() }
                if !Task.isCancelled {
                    plan = nil
                    selection.removeAll()
                }
            }
            let result = try await source.commit(preview, selected: selected)
            try Task.checkCancellation()
            notice = "已新增 \(result.added) 项，更新 \(result.updated) 项，跳过 \(result.duplicates) 项重复日程。"
        }
    }
}
