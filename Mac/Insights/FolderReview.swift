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
            ["document": "按篇", "outline": "章节", "records": "条目",
             "reference": "参考", "skip": "跳过", "reuse": "沿用原条目"][mode] ?? mode
        }
    }
    struct Finding: Decodable, Sendable {
        let id, offset: Int
        let title, insight, quote, voice: String
        let views: [String]
        var label: String {
            let tags = views.compactMap { key in
                Perspective(rawValue: key)?.name ?? ["knowledge": "知识", "decision": "决策", "event": "经历",
                    "profile": "画像", "preference": "偏好"][key]
            }
            let attribution = ["author": "作者自述，身份待确认", "team": "团队材料", "material": "资料观点"]
            return (tags + [attribution[voice] ?? "归属待确认"]).joined(separator: " · ")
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
                Text(snapshot?.root.lastPathComponent ?? "整理文件夹").font(.title2.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(snapshot == nil ? "选择文件夹…" : "更换…", action: choose).disabled(task != nil)
                Button("完成") { stop(); dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let snapshot {
                sourcePanel(snapshot)
                if let report {
                    footer(report)
                } else {
                    approval
                }
            } else {
                ContentUnavailableView("从现有资料开始", systemImage: "folder",
                    description: Text("先在本机查看目录和摘录。确认后再分析，不会替换现有卡片。"))
            }
            if task != nil {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(status).foregroundStyle(.secondary)
                    Spacer()
                    Button("停止", action: stop)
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
            failure = "模型设置已变化，请重新确认。"
        }
    }

    @ViewBuilder private func sourcePanel(_ snap: FolderSnapshot) -> some View {
        if report == nil {
            Text("已选 \(active.count) / \(snap.files.count) 份 · 仅摘录 \(snap.files.filter(\.partial).count) 份 · 跳过 \(snap.ignored) 项 · 未纳入 \(snap.omitted) 份 · 读取失败 \(snap.unreadable) 份")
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
                        Text(report.purpose).font(.headline)
                        if !report.skills.isEmpty {
                            Text(report.skills.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(report.rationale)
                        if !report.triage.isEmpty {
                            triageSummary(report, "candidate", "有来源的候选")
                            triageSummary(report, "unconfirmed", "作者身份待确认")
                            triageSummary(report, "unknown", "本轮没有形成判断")
                        }
                        if let check = report.check, let alternative = report.alternative {
                            Text("另一种解释 · " + alternative).font(.callout.weight(.medium))
                            Text(check.note)
                            sourceButton("“" + check.quote + "”", path: source(check.id)?.path ?? "", id: check.id, at: check.offset)
                        }
                        Text(report.uncertainty).foregroundStyle(.secondary)
                        Divider()
                    }
                    if let file = current {
                        Text(file.title).font(.headline)
                        Text(file.path + (file.partial ? " · 部分内容" : "")).font(.caption).foregroundStyle(.secondary)
                        Text((file.text as NSString).substring(from: min(offset, file.text.utf16.count)))
                            .font(.body).lineSpacing(4)
                        Button("在访达中显示") {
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
        let names = report.triage.filter { $0.state == state }.map(\.name)
        if !names.isEmpty {
            Text(title + " · " + names.joined(separator: "、")).font(.callout)
                .foregroundStyle(state == "unknown" ? Color.secondary : Color.primary)
        }
    }

    @ViewBuilder private func selection(_ snap: FolderSnapshot) -> some View {
        HStack {
            TextField("筛选路径或标题", text: $query).textFieldStyle(.roundedBorder)
            Button("全选") { toggle(snap.files.filter(matches), enabled: true) }
            Button("取消全选") { toggle(snap.files.filter(matches), enabled: false) }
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
                Section("分拣样例") {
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
                Section("判断依据 · 已抽读 \(result.sampled) 份") { sourceRows(result.evidence) }
            }
            if !result.duplicates.isEmpty {
                DisclosureGroup("相同内容 · \(result.duplicates.count) 份") { sourceRows(result.duplicates) }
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
                        Text("\(group.label) · \(group.match) · \(group.sources) 份 / \(group.items.count) 项")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            if !result.unmatched.isEmpty || !result.unresolved.isEmpty {
                DisclosureGroup("未匹配或缺少结构") { sourceRows(result.unmatched + result.unresolved) }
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
                Toggle("参考上次保存的方案 · " + saved.purpose, isOn: $usePlan).lineLimit(2)
            }
            HStack(spacing: 15) {
                Group {
                    if !plans.loaded || !pa.loaded {
                        Text("正在读取整理方案和模型配置")
                    } else if replay {
                        Text("所选资料未变，直接在本机重建目录，不调用模型。取消勾选可重新分析。")
                    } else if let model = pa.active, pa.shareExcerpts {
                        Text("分析时会向 \(model.name) 发送目录名、所选相对路径、标题和按需摘录\(plans.value[planID] != nil && usePlan ? "，以及上次方案" : "")。最多 10 次模型请求，可能产生费用。")
                    } else {
                        Text("分析需要在「设置 → 分析模型」选择模型供应商，并允许整理文件夹时发送所选资料摘录。本机预览不使用模型。")
                    }
                }.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(replay ? "本机复用" : "分析所选资料", action: analyze).buttonStyle(POSChoice(primary: true))
                    .disabled(!plans.loaded || pa.active == nil || (!replay && !pa.shareExcerpts) || active.isEmpty || task != nil)
            }
        }
    }

    private func footer(_ result: FolderReport) -> some View {
        HStack {
            let saved = plans.value[planID] != nil
            VStack(alignment: .leading, spacing: 3) {
                Text("模型请求 \(result.requests) 次 · 试跑 \(result.trials) 次 · 抽读 \(result.sampled) 份")
                Text(result.status == "ready" ? "仅保存方法、规则和文件指纹，不写入记忆。" : "本轮仅预览，不写入记忆。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("调整范围") { report = nil; offset = 0 }
            if saved { Button("移除方案") { var copy = plans.value; copy.removeValue(forKey: planID); plans.save(copy) } }
            if result.status == "ready" {
                Button(saved ? "更新方案" : "保存方案") {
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
        panel.message = "选择一组相关资料。将先在本机准备预览。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stop()
        failure = nil
        status = "正在本机读取目录"
        let id = ticket
        task = Task {
            defer { if id == ticket { task = nil } }
            let scan = Task.detached(priority: .userInitiated) {
                try FolderSnapshot.scan(url) { count, total in
                    Task { @MainActor in
                        guard id == ticket, task != nil else { return }
                        status = "正在本机整理目录 · \(count) / \(total)"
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
        status = "正在判断资料用途"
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
                            failure = "外部资料分析已暂停，整理已停止。"
                            return
                        }
                    }
                }
                defer { monitor.cancel() }
                let result = try await PicoHarness.folderAnalysis(work, model: model) { type, text in
                    if ticket == id && type == "progress" { status = text }
                }
                guard id == ticket, pa.revision == revision, work.replay || pa.shareExcerpts, await LocalStore.shared.allowsExternalAnalysis() else { return }
                report = result
                selected = result.evidence.first ?? result.groups.first?.items.first?.id
                offset = 0
            } catch { if id == ticket { failure = error.localizedDescription } }
        }
    }
}
