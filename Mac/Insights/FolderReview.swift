import AppKit
import SwiftUI

struct FolderRule: Codable, Sendable {
    let match, mode, focus: String
}

struct FolderPlan: Codable, Sendable {
    let purpose: String
    let rules: [FolderRule]
    let skills: [String]?
    let manifest: [String: String]?
    func matches(_ files: [FolderSource]) -> Bool {
        guard let manifest, manifest.count == files.count else { return false }
        return files.allSatisfy { manifest[$0.pathID] == $0.digest }
    }
}

struct FolderWork: Encodable, Sendable {
    let name: String
    let files: [FolderSource]
    let previous: FolderPlan?
    var replay: Bool { previous?.matches(files) == true }
}

struct FolderReport: Decodable, Sendable {
    struct Candidate: Decodable, Sendable {
        let id, offset: Int
        let title: String
    }
    struct Group: Decodable, Sendable {
        let match, mode, focus: String
        let sources: Int
        let items: [Candidate]
        var label: String {
            ["document": String(localized: "按篇"), "outline": String(localized: "章节"), "records": String(localized: "条目"),
             "reference": String(localized: "参考"), "skip": String(localized: "跳过"), "reuse": String(localized: "沿用原条目")][mode] ?? mode
        }
    }
    struct Finding: Decodable, Sendable {
        let id, offset: Int
        let title, insight, quote, voice: String
        let views: [String]
        var label: String {
            let tags = views.compactMap(FolderReport.facet)
            let attribution = ["author": String(localized: "作者自述，身份待确认"), "team": String(localized: "团队材料"), "material": String(localized: "资料观点")]
            return (tags + [attribution[voice] ?? String(localized: "归属待确认")]).joined(separator: " · ")
        }
    }
    struct Assessment: Decodable, Sendable {
        let key, name, state: String
    }
    let triage: [Assessment]
    struct Check: Decodable, Sendable {
        let id, offset: Int
        let note, quote: String
    }
    let findings: [Finding]
    let purpose, rationale, uncertainty: String
    let status: String
    let skills: [String]
    let alternative: String?
    let check: Check?
    let evidence, unmatched, unresolved, duplicates: [Int]
    let groups: [Group]
    let sampled, calls, requests, trials: Int
    func plan(for files: [FolderSource]) -> FolderPlan {
        .init(purpose: purpose, rules: groups.map { .init(match: $0.match, mode: $0.mode, focus: $0.focus) },
              skills: skills, manifest: Dictionary(uniqueKeysWithValues: files.map { ($0.pathID, $0.digest) }))
    }
}

// The local worker sends fixed progress labels alongside generated findings.
// Only display labels change. Plan names and skill values saved for reuse stay intact.
private extension FolderReport {
    static func facet(_ key: String) -> String? {
        switch key {
        case "knowledge": return String(localized: "知识")
        case "decision": return String(localized: "决策")
        case "event": return String(localized: "经历")
        case "preference": return String(localized: "偏好")
        case "change": return String(localized: "观点变化")
        default: return Perspective(rawValue: key)?.name
        }
    }

    static func skill(_ value: String) -> String {
        switch value {
        case "课程与案例": return String(localized: "课程与案例")
        case "复用已有整理": return String(localized: "复用已有整理")
        case "项目与决策": return String(localized: "项目与决策")
        case "研究与路线": return String(localized: "研究与路线")
        case "作者与个人线索": return String(localized: "作者与个人线索")
        default: return value
        }
    }

    var displayPurpose: String {
        guard status == "held" else { return purpose }
        switch purpose {
        case "待核对的试跑": return String(localized: "待核对的试跑")
        case "暂不提取": return String(localized: "暂不提取")
        default: return purpose
        }
    }

    var displayRationale: String {
        if status == "reused", rationale == "所选资料未变，已在本机复用上次规则。" {
            return String(localized: "所选资料未变，已在本机复用上次规则。")
        }
        if status == "held", rationale == "尚未确定资料的用途。" { return String(localized: "尚未确定资料的用途。") }
        return rationale
    }

    var displayUncertainty: String {
        if status == "reused", uncertainty == "只重建目录和出处，未重新生成样例。" {
            return String(localized: "只重建目录和出处，未重新生成样例。")
        }
        guard status == "held" else { return uncertainty }
        switch uncertainty {
        case "已到本轮预算上限。只保留本机试跑，不保存判断。": return String(localized: "已到本轮预算上限。只保留本机试跑，不保存判断。")
        case "没有适合提取或复用的条目。": return String(localized: "没有适合提取或复用的条目。")
        case "工具调用已达上限。": return String(localized: "工具调用已达上限。")
        case "连续重复同一操作，未获得新证据。": return String(localized: "连续重复同一操作，未获得新证据。")
        case "本轮没有形成可核对的完整方案。": return String(localized: "本轮没有形成可核对的完整方案。")
        default: return uncertainty
        }
    }

    static func progress(_ message: String) -> String {
        switch message {
        case "正在整理上下文": return String(localized: "正在整理上下文")
        case "正在思考": return String(localized: "正在思考")
        case "正在搜索资料": return String(localized: "正在搜索资料")
        case "正在核对摘录": return String(localized: "正在核对摘录")
        case "正在核对反例": return String(localized: "正在核对反例")
        case "正在处理工具结果": return String(localized: "正在处理工具结果")
        case "正在分析": return String(localized: "正在分析")
        case "正在等待分析结果": return String(localized: "正在等待分析结果")
        case "正在分析资料": return String(localized: "正在分析资料")
        default: break
        }
        let retry = "正在重试 · 第 "
        if message.hasPrefix(retry), message.hasSuffix(" 次") {
            let attempt = String(message.dropFirst(retry.count).dropLast(2))
            if Int(attempt) != nil { return String(localized: "正在重试 · 第 \(attempt) 次") }
        }
        let parts = message.components(separatedBy: " · 模型请求 ")
        guard parts.count == 2 else { return message }
        let progress = parts[1]
        let action: String
        switch parts[0] {
        case "判断提取对象": action = String(localized: "判断提取对象")
        case "查看目录": action = String(localized: "查看目录")
        case "核对原文": action = String(localized: "核对原文")
        case "查找关联": action = String(localized: "查找关联")
        case "试跑与核对反例": action = String(localized: "试跑与核对反例")
        case "核对出处和归属": action = String(localized: "核对出处和归属")
        case "暂缓提取": action = String(localized: "暂缓提取")
        default: return message
        }
        return String(localized: "\(action) · 模型请求 \(progress)")
    }
}

@MainActor
struct FolderReview: View {
    @EnvironmentObject private var pa: PASettings
    @Environment(\.dismiss) private var dismiss
    @StateObject private var plans = POInsightFile<[String: FolderPlan]>("FolderPlans.json", empty: [:], deferred: true)
    @State private var snapshot: FolderSnapshot?
    @State private var report: FolderReport?
    @State private var task: Task<Void, Never>?
    @State private var ticket = UUID()
    @State private var status = ""
    @State private var failure: String?
    @State private var excluded: Set<Int> = []
    @State private var selected: Int?
    @State private var query = ""
    @State private var usePlan = true
    @State private var offset = 0

    private var active: [FolderSource] {
        (snapshot?.files ?? []).filter { !excluded.contains($0.id) }
    }
    private var current: FolderSource? {
        guard let selected, let snapshot, snapshot.files.indices.contains(selected - 1) else { return nil }
        return snapshot.files[selected - 1]
    }
    private var planID: String {
        let scope = excluded.sorted().compactMap { i in snapshot?.files[i-1].path }.joined(separator: "\n")
        return Library.hash((snapshot?.key ?? "") + "\n" + (pa.active?.historyID ?? "") + "\n" + scope)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(snapshot?.root.lastPathComponent ?? String(localized: "整理文件夹")).font(.title2.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(snapshot == nil ? String(localized: "选择文件夹…") : String(localized: "更换…"), action: choose).disabled(task != nil)
                Button(String(localized: "完成")) { stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let snapshot {
                sourcePanel(snapshot)
                if let report {
                    footer(report)
                } else {
                    approval
                }
            } else {
                ContentUnavailableView(String(localized: "从现有资料开始"), systemImage: "folder",
                    description: Text(String(localized: "先在本机查看目录和摘录。确认后再分析，不会替换现有卡片。")))
            }
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    Button(String(localized: "停止"), action: stop)
                }
            }
            if let message = failure ?? plans.issue {
                Text(message).foregroundStyle(.red).font(.callout).lineLimit(3)
            }
        }
        .padding(22).frame(width: 820, height: 584)
        .task { await pa.loadIfNeeded() }
        .task { await plans.loadIfNeeded() }
        .onDisappear { stop() }
        .onChange(of: pa.revision) { _, _ in
            stop()
            report = nil
            failure = String(localized: "模型设置已变化，请重新确认。")
        }
    }

    @ViewBuilder private func sourcePanel(_ snap: FolderSnapshot) -> some View {
        if report == nil {
            let partial = snap.files.filter(\.partial).count.formatted()
            Text(String(localized: "已选 \(active.count.formatted()) / \(snap.files.count.formatted()) 份 · 仅摘录 \(partial) 份 · 跳过 \(snap.ignored.formatted()) 项 · 未纳入 \(snap.omitted.formatted()) 份 · 读取失败 \(snap.unreadable.formatted()) 份"))
                .font(.callout).foregroundStyle(.secondary)
        }
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                if let report {
                    resultList(report)
                } else {
                    selection(snap)
                }
            }.frame(width: 338)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let report {
                        Text(report.displayPurpose).font(.headline)
                        if !report.skills.isEmpty {
                            Text(report.skills.map(FolderReport.skill).joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(report.displayRationale)
                        if !report.triage.isEmpty {
                            triageSummary(report, "candidate", String(localized: "有来源的候选"))
                            triageSummary(report, "unconfirmed", String(localized: "作者身份待确认"))
                            triageSummary(report, "unknown", String(localized: "本轮没有形成判断"))
                        }
                        if let check = report.check, let alternative = report.alternative {
                            Text(String(localized: "另一种解释 · \(alternative)")).font(.callout.weight(.medium))
                            Text(check.note)
                            sourceButton("“" + check.quote + "”", path: source(check.id)?.path ?? "", id: check.id, at: check.offset)
                        }
                        Text(report.displayUncertainty).foregroundStyle(.secondary)
                        Divider()
                    }
                    if let file = current {
                        Text(file.title).font(.headline)
                        Text(file.partial ? String(localized: "\(file.path) · 部分内容") : file.path).font(.caption).foregroundStyle(.secondary)
                        Text((file.text as NSString).substring(from: min(offset, file.text.utf16.count)))
                            .font(.body).lineSpacing(4)
                        Button(String(localized: "在访达中显示")) {
                            if let url = Library.url(file.path, under: snap.root) {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }.buttonStyle(.link)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.id("\(selected ?? 0)-\(offset)-\(report == nil)")
        }.frame(maxHeight: .infinity)
    }

    @ViewBuilder private func triageSummary(_ report: FolderReport, _ state: String, _ title: String) -> some View {
        let names = report.triage.filter { $0.state == state }.map { FolderReport.facet($0.key) ?? $0.name }
        if !names.isEmpty {
            Text(title + " · " + names.joined(separator: String(localized: "、"))).font(.callout)
                .foregroundStyle(state == "unknown" ? Color.secondary : Color.primary)
        }
    }

    @ViewBuilder private func selection(_ snap: FolderSnapshot) -> some View {
        HStack {
            TextField(String(localized: "筛选路径或标题"), text: $query).textFieldStyle(.roundedBorder)
            Button(String(localized: "全选")) { toggle(snap.files.filter(matches), enabled: true) }
            Button(String(localized: "取消全选")) { toggle(snap.files.filter(matches), enabled: false) }
        }.disabled(task != nil)
        List(snap.files.filter(matches)) { source in
            HStack {
                Toggle("", isOn: Binding(get: { !excluded.contains(source.id) },
                    set: { toggle([source], enabled: $0) })).labelsHidden().disabled(task != nil)
                sourceButton(source.title, path: source.path, id: source.id)
            }
        }.listStyle(.inset)
    }

    private func matches(_ f: FolderSource) -> Bool {
        query.isEmpty || f.path.localizedCaseInsensitiveContains(query) || f.title.localizedCaseInsensitiveContains(query)
    }
    private func toggle(_ files: [FolderSource], enabled: Bool) {
        let ids = files.map(\.id)
        if enabled { excluded.subtract(ids) } else { excluded.formUnion(ids) }
    }
    private func sourceButton(_ title: String, path: String, id: Int, at: Int = 0) -> some View {
        Button {
            selected = id
            offset = at
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).lineLimit(2).foregroundStyle(selected == id && offset == at ? Color.accentColor : .primary)
                Text(path).lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func resultList(_ result: FolderReport) -> some View {
        List {
            if !result.findings.isEmpty {
                Section(String(localized: "分拣样例")) {
                    ForEach(result.findings.indices, id: \.self) { i in
                        let finding = result.findings[i]
                        Button {
                            selected = finding.id
                            offset = finding.offset
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(finding.label).font(.caption).foregroundStyle(.secondary)
                                Text(finding.title).font(.headline)
                                Text(finding.insight).fixedSize(horizontal: false, vertical: true)
                                Text("“" + finding.quote + "”").lineLimit(3).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain)
                    }
                }
            }
            if !result.evidence.isEmpty {
                Section(String(localized: "判断依据 · 已抽读 \(result.sampled.formatted()) 份")) { sourceRows(result.evidence) }
            }
            if !result.duplicates.isEmpty {
                DisclosureGroup(String(localized: "相同内容 · \(result.duplicates.count.formatted()) 份")) { sourceRows(result.duplicates) }
            }
            ForEach(result.groups.indices, id: \.self) { index in
                let group = result.groups[index]
                DisclosureGroup {
                    ForEach(group.items.indices, id: \.self) { n in
                        let item = group.items[n]
                        if let file = source(item.id) {
                            sourceButton(item.title, path: file.path, id: item.id, at: item.offset)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.focus)
                        Text(String(localized: "\(group.label) · \(group.match) · \(group.sources.formatted()) 份 / \(group.items.count.formatted()) 项"))
                            .foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            if !result.unmatched.isEmpty || !result.unresolved.isEmpty {
                DisclosureGroup(String(localized: "未匹配或缺少结构")) { sourceRows(result.unmatched + result.unresolved) }
            }
        }.listStyle(.inset)
    }

    private func source(_ id: Int) -> FolderSource? {
        guard let files = snapshot?.files, files.indices.contains(id-1) else { return nil }
        return files[id-1]
    }
    private func sourceRows(_ ids: [Int]) -> some View {
        ForEach(ids, id: \.self) { id in
            if let file = source(id) { sourceButton(file.title, path: file.path, id: id) }
        }
    }

    private var replay: Bool { usePlan && plans.value[planID]?.matches(active) == true }
    private var approval: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let saved = plans.value[planID] {
                Toggle(String(localized: "参考上次保存的方案 · \(saved.purpose)"), isOn: $usePlan).lineLimit(2)
            }
            HStack(spacing: 15) {
                Group {
                    if !plans.loaded || !pa.loaded {
                        Text(String(localized: "正在读取整理方案和模型配置"))
                    } else if replay {
                        Text(String(localized: "所选资料未变，直接在本机重建目录，不调用模型。取消勾选可重新分析。"))
                    } else if let model = pa.active, pa.shareExcerpts {
                        if plans.value[planID] != nil && usePlan {
                            Text(String(localized: "分析时会向 \(model.name) 发送目录名、所选相对路径、标题和按需摘录，以及上次方案。最多 10 次模型请求，可能产生费用。"))
                        } else {
                            Text(String(localized: "分析时会向 \(model.name) 发送目录名、所选相对路径、标题和按需摘录。最多 10 次模型请求，可能产生费用。"))
                        }
                    } else {
                        Text(String(localized: "分析需要在「设置 → 分析模型」选择模型供应商，并允许整理文件夹时发送所选资料摘录。本机预览不使用模型。"))
                    }
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(replay ? String(localized: "本机复用") : String(localized: "分析所选资料"), action: analyze).buttonStyle(POSChoice(primary: true))
                    .disabled(!plans.loaded || pa.active == nil || (!replay && !pa.shareExcerpts) || active.isEmpty || task != nil)
            }
        }
    }

    private func footer(_ result: FolderReport) -> some View {
        HStack {
            let saved = plans.value[planID] != nil
            VStack(alignment: .leading, spacing: 3) {
                Text(String(localized: "模型请求 \(result.requests.formatted()) 次 · 试跑 \(result.trials.formatted()) 次 · 抽读 \(result.sampled.formatted()) 份"))
                Text(result.status == "ready" ? String(localized: "仅保存方法、规则和文件指纹，不写入记忆。") : String(localized: "本轮仅预览，不写入记忆。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(String(localized: "调整范围")) { report = nil; offset = 0 }
            if saved { Button(String(localized: "移除方案")) { var copy = plans.value; copy.removeValue(forKey: planID); plans.save(copy) } }
            if result.status == "ready" {
                Button(saved ? String(localized: "更新方案") : String(localized: "保存方案")) {
                    var copy = plans.value
                    copy[planID] = result.plan(for: active)
                    plans.save(copy)
                }.buttonStyle(POSChoice(primary: true))
            }
        }
    }

    private func stop() {
        ticket = UUID()
        task?.cancel()
        task = nil
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = String(localized: "选择一组相关资料。将先在本机准备预览。")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stop()
        failure = nil
        status = String(localized: "正在本机读取目录")
        let id = ticket
        task = Task {
            defer { if id == ticket { task = nil } }
            let scan = Task.detached(priority: .userInitiated) {
                try FolderSnapshot.scan(url) { count, total in
                    Task { @MainActor in
                        guard id == ticket, task != nil else { return }
                        status = String(localized: "正在本机整理目录 · \(count.formatted()) / \(total.formatted())")
                    }
                }
            }
            do {
                let next = try await withTaskCancellationHandler(operation: { try await scan.value }, onCancel: { scan.cancel() })
                guard id == ticket else { return }
                snapshot = next
                selected = next.files.first?.id
                excluded = []; offset = 0; query = ""; report = nil; usePlan = true
            } catch { if id == ticket { failure = error.localizedDescription } }
        }
    }

    private func analyze() {
        guard let snap = snapshot, let model = pa.active, replay || pa.shareExcerpts, !active.isEmpty else { return }
        stop()
        let id = ticket, revision = pa.revision
        let work = FolderWork(name: snap.root.lastPathComponent, files: active, previous: usePlan ? plans.value[planID] : nil)
        status = String(localized: "正在判断资料用途")
        failure = nil
        task = Task {
            defer { if id == ticket { task = nil } }
            do {
                let monitor = Task {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(1))
                        guard id == ticket else { return }
                        if !(await LocalStore.shared.allowsExternalAnalysis()), id == ticket {
                            stop()
                            failure = String(localized: "外部资料分析已暂停，整理已停止。")
                            return
                        }
                    }
                }
                defer { monitor.cancel() }
                let result = try await PicoHarness.folderAnalysis(work, model: model) { type, text in
                    if ticket == id && type == "progress" { status = FolderReport.progress(text) }
                }
                guard id == ticket, pa.revision == revision, work.replay || pa.shareExcerpts, await LocalStore.shared.allowsExternalAnalysis() else { return }
                report = result
                selected = result.evidence.first ?? result.groups.first?.items.first?.id
                offset = 0
            } catch { if id == ticket { failure = error.localizedDescription } }
        }
    }
}
