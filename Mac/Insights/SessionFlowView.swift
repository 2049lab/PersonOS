import SwiftUI

/// The same authorized document is followed across the queue and published views.
/// Its ID alone never suffices to join a prior result to a new version.
@MainActor struct SessionFlowView: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var store: TimelineReadingStore
    @ObservedObject var organizer: SessionOrganizer

    typealias Source = SessionFlowSources.Row
    @State private var sources = [Source]()
    @State private var index: Index?
    @State private var selection: String?
    @State private var query = ""
    @State private var revision: Int?
    @State private var failed = false
    @State private var refresh = 0
    @FocusState private var searching: Bool

    private struct Index: Sendable {
        let evidence: SessionFlowEvidence
        let sessions: [String: SessionReadings.Session]

        init(_ snapshot: SessionReadings.Snapshot) {
            evidence = SessionFlowEvidence(snapshot: snapshot)
            sessions = Dictionary(grouping: snapshot.sessions, by: \.originalID).compactMapValues {
                $0.count == 1 ? $0.first : nil
            }
        }

        func reading(_ source: Source) -> SessionReadings.Session? {
            guard let result = sessions[source.id], source.l2 == .completed,
                  let ref = result.refs.first, ref.item == source.item, ref.version == source.version else { return nil }
            return result
        }
    }

    private struct Revision: Hashable {
        let library, refresh: Int
        let running, paused: Bool
        let snapshot: UUID
    }

    private var current: Index? { index?.evidence.snapshotID == store.snapshot.id ? index : nil }
    private var visible: Bool { owner.canPresent && owner.page == .memory && owner.memoryTab == .flow }
    private var request: Revision {
        Revision(library: owner.revision, refresh: refresh, running: organizer.running, paused: organizer.paused,
                 snapshot: store.snapshot.id)
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = revision == owner.revision && visible ? sources : []
        let matches = term.isEmpty ? shown : shown.filter { item in
            item.title.localizedStandardContains(term) || item.agent.localizedStandardContains(term) ||
                current?.reading(item)?.title.localizedStandardContains(term) == true
        }
        let selected = matches.first { $0.id == selection } ?? matches.first
        POSSplitView {
            directory(matches, selected: selected?.id)
        } detail: {
            VStack(alignment: .leading, spacing: 0) {
                FlowStatus(owner: owner, organizer: organizer, count: shown.count)
                Divider().padding(.vertical, 16)
                if let selected {
                    let summary = current?.reading(selected)
                    SessionFlowDocument(owner: owner, source: selected, summary: summary,
                                        evidence: summary == nil ? nil : current?.evidence,
                                        authorized: organizer.l2Enabled || organizer.legacy,
                                        clues: organizer.l3Enabled || organizer.legacy,
                                        paused: organizer.paused)
                        .id(selected.id + "/" + String(selected.version))
                } else {
                    empty(searching: !term.isEmpty)
                }
            }
        }
        .privacySensitive()
        .onChange(of: owner.memoryFindFocus) { searching = true }
        .task(id: store.snapshot.id) {
            let snapshot = store.snapshot
            let task = Task.detached(priority: .userInitiated) { Index(snapshot) }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled && visible && store.snapshot.id == snapshot.id { index = result }
        }
        .task(id: request) { await observe(request) }
        .onDisappear { sources = []; revision = nil; index = nil }
    }

    private func observe(_ key: Revision) async {
        func valid() -> Bool { !Task.isCancelled && visible && request == key }
        while valid() {
            do {
                let fresh = try await SessionFlowSources.load(canPresent: valid)
                guard valid() else { return }
                if fresh != sources { sources = fresh }
                if selection == nil { selection = fresh.first?.id }
                revision = key.library
                failed = false
            } catch {
                guard valid() else { return }
                sources = []
                failed = true
                revision = key.library
            }
            guard organizer.running || organizer.legacy || failed else { return }
            do { try await Task.sleep(for: .seconds(organizer.running ? 3 : 10)) } catch { return }
        }
    }

    private func directory(_ items: [Source], selected: String?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("会话").font(.posSection)
                Text(items.count.formatted()).font(.posControl.monospacedDigit()).foregroundStyle(Color.hint)
                Spacer()
            }.padding(.horizontal, 9)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.hint)
                TextField("搜索会话", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") } }
            }.font(.posControl).padding(.horizontal, 10).frame(height: 30)
                .background(Color.ink.opacity(0.045), in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 4)
            POSDirectoryRows {
                ForEach(items) { item in
                    let reading = current?.reading(item)
                    Button { selection = item.id } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(reading?.title ?? item.title).font(.posBody.weight(.medium))
                                .lineLimit(2).multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                Text(item.agent)
                                if let date = item.date { Text(date, format: .dateTime.month().day()) }
                                Spacer(minLength: 4)
                                Text(reading == nil ? item.l2.title : "有摘要").lineLimit(1)
                            }.font(.posMeta).foregroundStyle(Color.hint)
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            .background(Color.iris.opacity(selected == item.id ? 0.085 : 0),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }.buttonStyle(.plain).accessibilityAddTraits(selected == item.id ? .isSelected : [])
                }
            }
        }
    }

    private func empty(searching: Bool) -> some View {
        VStack(spacing: 12) {
            if failed {
                Text("暂时无法核对会话").font(.posTitle)
                Button("重新检查") { refresh += 1 }.buttonStyle(POSChoice())
            } else if revision == nil {
                ProgressView("正在核对会话").controlSize(.small)
            } else if searching {
                Text("没有匹配的会话").foregroundStyle(Color.hint)
            } else {
                Text("从第一段会话开始").font(.posSection)
                Text("导入后可以先看原话和本机统计。生成摘要前会单独征求授权。")
                    .font(.posBody).foregroundStyle(Color.hint)
                Button("打开连接器") { owner.route(.sources) }.buttonStyle(POSChoice())
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FlowStatus: View {
    @ObservedObject var owner: PersonModel
    @ObservedObject var organizer: SessionOrganizer
    let count: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                Image(systemName: organizer.paused ? "pause.circle" : "waveform.path")
                    .font(.system(size: 16)).foregroundStyle(Color.iris)
                Text(organizer.progressTitle).font(.posBody.weight(.medium))
                if let ready = organizer.l2Count, count >= ready && count > 0 {
                    Text("摘要 \(ready.formatted()) / \(count.formatted())").monospacedDigit().foregroundStyle(Color.hint)
                }
                Spacer(minLength: 4)
                if organizer.canPause || organizer.pausing {
                    Button(organizer.pausing ? "正在暂停" : organizer.paused ? "继续" : "暂停") {
                        let target = !organizer.paused
                        Task { await organizer.setPaused(target) }
                    }.buttonStyle(POSChoice()).disabled(organizer.pausing)
                }
                Button {
                    owner.settingsKey = ControlCenterView.sessionIndexKey
                    owner.route(.settings)
                } label: { Image(systemName: "slider.horizontal.3").font(.posTitle) }
                    .help("会话整理设置").accessibilityLabel("会话整理设置")
            }.font(.posControl)
            if let p = organizer.progress, organizer.running || p.state == "running" || p.state == "waiting" {
                if let fraction = p.fraction { ProgressView(value: fraction).tint(Color.iris) }
                HStack(spacing: 12) {
                    Text(p.stageTitle)
                    if p.total > 0 { Text("\(p.completed) / \(p.total) \(p.unitTitle)") }
                    if p.inFlight > 0 { Text("\(p.inFlight) 个请求进行中") }
                    if p.retry > 0 { Text("\(p.retry) 个待重试") }
                    if p.blocked > 0 { Text("\(p.blocked) 个需检查") }
                    Spacer()
                    Text(Duration.seconds(p.elapsed).formatted(.time(pattern: .minuteSecond)))
                }.font(.posMeta.monospacedDigit()).foregroundStyle(Color.hint)
            }
            if let issue = organizer.issue { Text(issue).font(.posControl).foregroundStyle(POS.posTextWarning) }
        }
    }
}
