import Foundation
import SwiftUI

struct StoryReply: Decodable, Sendable {
    struct Entry: Decodable, Identifiable, Sendable {
        let id, title, names: String
        let at: Double
        let amount: Int
        var summary: String? = nil
        var speakerNames: [String: String]? = nil
        var kind: String? = nil
    }
    struct Step: Decodable, Sendable {
        let name, title, body, phase, source, note: String
        let original: String?
        let child, head: String?
        var offset: Int? = nil
        let at: Double
    }
    let status: String
    let step, stamp: String?
    let stats: [String: Int]?
    let items: [Entry]?
    let steps: [Step]?
    let more: Bool?
    var reviews: [DecisionTopic]? = nil
    var displayName: String? = nil
}

enum StoryWorker {
    private struct Request: Encodable {
        let action: String
        let mode: Int
        let query: String
        let id: String?
        let offset: Int
        let excluded: [String]?
    }
    static func call(_ action: String, mode: Int = 0, query: String = "", id: String? = nil,
                     offset: Int = 0, excluded: [String]? = nil) async throws -> StoryReply {
        try await Task.detached(priority: action == "sync" ? .background : .userInitiated) {
            let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
            let fixture = binary.appendingPathComponent("Resources/Kristal/stories.py")
            let script = Bundle.main.url(forResource: "stories", withExtension: "py", subdirectory: "Kristal")
                ?? (FileManager.default.fileExists(atPath: fixture.path) ? fixture :
                    binary.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/stories.py"))
            let helper = binary.deletingLastPathComponent().appendingPathComponent("Helpers/PersonOSVision")
            let job = Process(), input = Pipe(), output = Pipe()
            job.executableURL = WorkerRuntime.stories.python(for: script)
            job.arguments = ["-IB", script.path, Library.support.path, Library.kristal.path, Library.media.path, helper.path]
            job.currentDirectoryURL = script.deletingLastPathComponent()
            job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
            job.standardInput = input
            job.standardOutput = output
            job.standardError = FileHandle.nullDevice
            job.qualityOfService = action == "sync" ? .utility : .userInitiated
            let data = try JSONEncoder().encode(Request(action: action, mode: mode, query: query,
                                                        id: id, offset: offset, excluded: excluded))
            try job.run()
            let writer = input.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            try writer.write(contentsOf: data)
            try writer.close()
            let result = try output.fileHandleForReading.readToEnd() ?? Data()
            job.waitUntilExit()
            guard job.terminationStatus == 0 else { throw LocalFailure("本机建模组件未能完成操作") }
            return try JSONDecoder().decode(StoryReply.self, from: result)
        }.value
    }
}

/// One writer per app. The worker also takes a file lock across launches.
@MainActor
final class TimeStories: ObservableObject {
    @Published private(set) var stamp: String?
    @Published private(set) var stats: [String: Int] = [:]
    @Published private(set) var failed = false
    @Published var reviewLens = 0
    @Published var reviewSelection = ""
    @Published var reviewFindFocus = 0
    private var running = false
    private var pending = false
    private var scheduled: Task<Void, Never>?
    private weak var model: PersonModel?

    func schedule(_ owner: PersonModel, after seconds: Int = 2) {
        model = owner
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
    func conceal() {
        scheduled?.cancel()
        stamp = nil
        reviewSelection = ""
        reviewLens = 0
        stats = [:]
    }
    func refresh() {
        guard let model, model.canPresent else { return }
        if running { pending = true; return }
        running = true
        pending = false
        Task {
            defer {
                running = false
                if model.canPresent { schedule(model, after: pending ? 2 : 90) }
            }
            do {
                let state = try await StoryWorker.call("status")
                guard model.canPresent else { return }
                if state.status != "ready" {
                    stamp = nil
                    failed = false
                }
                let reply = state.status == "ready" ? state : try await StoryWorker.call("sync")
                guard model.canPresent else { return }
                if reply.status == "ready" {
                    if stamp != reply.stamp { stats = reply.stats ?? [:]; stamp = reply.stamp }
                    failed = false
                } else if reply.status == "changed" || reply.status == "waiting" {
                    pending = true
                } else { failed = true }
            } catch { stamp = nil; failed = true }
        }
    }
}

private typealias Palette = POInsightPalette

@MainActor
struct TimeStoriesView: View {
    @ObservedObject var model: TimeStories
    let open: (String) -> Void
    @State private var mode = 0
    @State private var query = ""
    @State private var rows: [StoryReply.Entry] = []
    @State private var selected: String?
    @State private var more = false
    @State private var loading = false
    @State private var issue = false
    @State private var inventory = false
    @State private var page = 0

    private var formal: Bool { model.stats["formal"] == 1 }
    private var sections: [String] {
        formal ? ["主线","事项","全部原件","目标","人物","视频","按天回顾","跨来源主线","AI 会话"] : ["跨来源","全部主线","全部原件"]
    }
    private var statKey: String {
        let keys = formal ? ["thread","matter","total","goal","person","video","day","mixed","session"] : ["mixed","stories","total"]
        return keys.indices.contains(mode) ? keys[mode] : keys[0]
    }
    private func choose(_ value: Int) {
        guard value != mode else { return }
        reset()
        mode = value
    }

    private var active: StoryReply.Entry? { rows.first { $0.id == selected } ?? rows.first }
    private var request: String { "\(model.stamp ?? "")/\(mode)/\(page)/\(query)" }
    var body: some View {
        POSSplitView(showsDirectory: model.stamp != nil) {
            directory
        } detail: {
            if model.failed || issue {
                VStack(spacing: 12) {
                    Text("本机主线暂时无法更新").font(.posSection)
                    Button("重新整理") { issue = false; page = 0; model.refresh() }.buttonStyle(POSChoice())
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.stamp == nil {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.small)
                    Text("正在本机整理时间线").font(.posSection)
                    Text("整理期间可以继续使用其他页面").font(.posBody).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let entry = active {
                StoryTimeline(entry: entry, mode: mode, stamp: model.stamp ?? "", open: open,
                              invalidated: { model.refresh() }).id("\(mode)/\(entry.id)/\(model.stamp ?? "")")
            } else if loading {
                ProgressView().controlSize(.small)
            } else {
                Text(query.isEmpty ? "还没有这类记录" : "没有匹配的记录")
                    .foregroundStyle(Palette.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { model.refresh() }
        .onChange(of: model.stamp) { _,_ in if !sections.indices.contains(mode) { mode = 0 }; reset() }
        .onChange(of: query) { _,_ in reset() }
        .task(id: request) { await load() }
    }
    private func reset() {
        page = 0; selected = nil; rows = []; more = false; issue = false
    }
    private func load() async {
        guard let stamp = model.stamp else { return }
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            if !query.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
            let reply = try await StoryWorker.call("list", mode: mode, query: query, offset: page*50)
            guard !Task.isCancelled else { return }
            guard reply.stamp == stamp else { reset(); model.refresh(); return }
            rows = (page == 0 ? [] : rows) + (reply.items ?? [])
            more = reply.more ?? false
            issue = false
        } catch { if !Task.isCancelled { issue = true } }
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack {
                POSValueMenu(label: "查看", choices: sections,
                    current: sections.indices.contains(mode) ? sections[mode] : sections[0], select: choose)
                Spacer()
                let count = model.stats[statKey] ?? 0
                Text(count.formatted()).font(.posTime).foregroundStyle(Palette.muted)
            }
            if formal {
                HStack(spacing: POS.posSpace4) {
                    ForEach([0, 1, 3, 4, 5], id: \.self) { i in
                        Button { choose(i) } label: {
                            Text(sections[i]).font(.posMeta).fixedSize().frame(maxWidth: .infinity)
                                .padding(.vertical, POS.posSpace8)
                                .foregroundStyle(mode == i ? Palette.violet : Palette.muted)
                                .posSelection(mode == i, sliding: false)
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("查找内容或来源", text: $query).textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                }
            }.foregroundStyle(Palette.muted).padding(10).background(Palette.cloud, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
            POSDirectoryRows {
                ForEach(rows) { item in
                    Button { selected = item.id } label: {
                        VStack(alignment: .leading, spacing: POS.posSpace4) {
                            Text(verbatim: item.title).font(.posControl).lineLimit(2)
                            HStack {
                                Text(item.names).lineLimit(1)
                                Spacer()
                                Text(Date(timeIntervalSince1970: item.at), format: .dateTime.year(.twoDigits).month().day())
                            }.font(.posMeta).foregroundStyle(Palette.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(POS.posSpace12)
                            .posSelection(active?.id == item.id, sliding: true)
                    }.buttonStyle(POSNavigationButton())
                }
                if more {
                    Button("显示更多") { page += 1 }.buttonStyle(POSChoice()).disabled(loading)
                }
            }
            Button { inventory.toggle() } label: {
                HStack {
                    Text(formal ? "TiMem · \((model.stats["segments"] ?? 0).formatted()) 段记忆" : "自动整理 · \((model.stats["total"] ?? 0).formatted()) 份原件")
                    Image(systemName: "info.circle")
                }.font(.posMeta).foregroundStyle(Palette.muted)
            }.popover(isPresented: $inventory) { coverage }
        }
    }

    private var sources: [String] {
        model.stats.keys.filter { $0.hasPrefix("source.") }.sorted {
            (model.stats[$0] ?? 0) > (model.stats[$1] ?? 0)
        }
    }
    private var coverage: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            Text("本机原件").font(.posSection)
            ForEach(sources, id: \.self) { key in
                let name = String(key.dropFirst("source.".count))
                HStack {
                    Text(name)
                    Spacer()
                    Text((model.stats[key] ?? 0).formatted()).font(.posTime)
                }.font(.posBody)
            }
            Rule()
            Text("\((model.stats["native"] ?? 0).formatted()) 份有文字内容，可用于关联。")
            Text("\((model.stats["linkedSources"] ?? 0).formatted()) 份已出现在主线里。")
            if formal {
                Text("已整理 \(model.stats["matter"] ?? 0) 件事，\(model.stats["thread"] ?? 0) 条主线。\(model.stats["mixed"] ?? 0) 条有多种活动来源。")
                Text("视频在本机识别，已整理 \(model.stats["scenes"] ?? 0) 段画面和 \(model.stats["speech"] ?? 0) 段转写。")
                Text("已授权的文本由 DeepSeek 加工。主线仅反映本次生成时的记录。原件更新或移除后，受影响的记忆会隐藏。")
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("单帧预览和原始资料可在全部原件查看。").foregroundStyle(Palette.muted)
            }
        }.font(.posMeta).padding(POS.posSpace20).frame(width: 312)
    }
}

/// Resolve a cited memory again when opened. Its sources may have changed since the answer.
struct QuestionStoryView: View {
    let reference: POReference
    let model: PersonModel
    @State private var result: QuestionStories?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            HStack {
                Text(reference.source).foregroundStyle(Palette.muted)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let result {
                if let reply = result.reply, reply.status == "ready", let stamp = reply.stamp,
                   let entry = reply.items?.first, "story:" + entry.id == reference.id {
                    StoryTimeline(entry: entry, mode: 0, stamp: stamp,
                                  open: { model.questionStory = nil; model.open($0) },
                                  invalidated: { self.result = QuestionStories(reply: nil) })
                } else {
                    Text("这条记忆已变化或暂时不可用。").frame(maxHeight: .infinity)
                }
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
        }
        .padding(24).frame(width: 720, height: 560)
        .task(id: reference.id) {
            result = await model.local.questionStories(id: String(reference.id.dropFirst("story:".count)))
        }
    }
}

@MainActor
private struct StoryTimeline: View {
    let entry: StoryReply.Entry
    let mode: Int
    let stamp: String
    let open: (String) -> Void
    let invalidated: () -> Void
    @State private var rows: [StoryReply.Step] = []
    @State private var more = false
    @State private var page = 0
    @State private var loading = false
    @State private var failed = false
    @State private var source: StoryReply.Entry?
    @State private var expanded: Set<Int> = []
    private let phases = ["started":"起点", "continued":"后续", "reference":"参考资料",
                          "pending":"待定", "changed":"变化", "uncertain":"待核实"]

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(verbatim: entry.title).font(.posSection).lineLimit(2).textSelection(.enabled)
            HStack {
                Text(entry.names).lineLimit(1)
                if mode != 2 && !entry.id.hasPrefix("matter:") { Text("·  \(entry.amount) 份原件") }
                Spacer()
                if mode == 2, let id = rows.first?.original {
                    Button("打开原件") { open(id) }.buttonStyle(POSChoice())
                }
            }.font(.posMeta).foregroundStyle(Palette.muted)
            if mode != 2 && entry.summary == nil {
                Text("按时间查看相关片段和原始出处").font(.posMeta).foregroundStyle(Palette.muted)
            }
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let summary = entry.summary, !summary.isEmpty {
                        Text(verbatim: summary).font(.posBody).lineSpacing(5).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(POS.posSpace12).background(Palette.cloud, in: RoundedRectangle(cornerRadius: POS.posRadiusSmall))
                            .padding(.bottom, POS.posSpace20)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { i,row in
                        step(i, row)
                    }
                    if failed { Text("内容已变化，请重新打开。").foregroundStyle(Palette.muted) }
                    if loading { ProgressView().controlSize(.small) }
                    if more { Button("继续阅读") { page += 1 }.buttonStyle(POSChoice()).disabled(loading) }
                }
            }
        }
        .sheet(item: $source) { row in
            VStack {
                HStack { Spacer(); Button("完成") { source = nil }.keyboardShortcut(.cancelAction) }
                StoryTimeline(entry: row, mode: row.id.hasPrefix("matter:") ? 1 : 2, stamp: stamp, open: { source = nil; open($0) },
                              invalidated: { source = nil; invalidated() })
            }.padding(24).frame(width: 720, height: 560)
        }
        .task(id: page) {
            loading = true
            defer { loading = false }
            do {
                let res = try await StoryWorker.call("detail", mode: mode, id: entry.id, offset: mode == 2 ? page : page*40)
                guard !Task.isCancelled else { return }
                guard res.stamp == stamp else { rows = []; failed = true; invalidated(); return }
                rows += res.steps ?? []
                more = res.more ?? false
            } catch { failed = true }
        }
    }
    private func step(_ i: Int, _ row: StoryReply.Step) -> some View {
        HStack(alignment: .top, spacing: POS.posSpace12) {
            if mode != 2 {
                VStack(spacing: 0) {
                    Circle().fill(Palette.violet).frame(width: 8,height: 8).padding(.top, 7)
                    Rectangle().fill(Palette.line).frame(width: 1)
                }
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                if mode != 2 || i == 0 {
                    HStack {
                        Text(row.child != nil ? "事项" : row.name).foregroundStyle(Palette.violet)
                        if row.phase != "video" {
                            Text(Date(timeIntervalSince1970: row.at), format: .dateTime.year().month().day().hour().minute())
                        }
                        if let label = phases[row.phase] { Text(label) }
                        Spacer()
                        if let child = row.child {
                            Button("展开事项") {
                                source = .init(id: child, title: row.head ?? row.title, names: row.note,
                                               at: row.at, amount: 1, summary: row.body)
                            }.foregroundStyle(Palette.violet)
                        } else if mode != 2 {
                            Button("查看出处") {
                                source = .init(id: row.source, title: row.title, names: row.name, at: row.at, amount: 1)
                            }.foregroundStyle(Palette.violet)
                        }
                    }.font(.posMeta).foregroundStyle(Palette.muted)
                    if let head = row.head, !head.isEmpty {
                        Text(verbatim: head).font(.posControl).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if !row.note.isEmpty { Text(verbatim: row.note).font(.posMeta).foregroundStyle(Palette.muted) }
                }
                Text(verbatim: row.body.isEmpty ? "仅有时间和原件记录" : row.body)
                    .font(.posBody).lineSpacing(5).textSelection(.enabled)
                    .lineLimit(mode != 2 && !expanded.contains(i) ? 6 : nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if mode != 2 && (row.body.count > 120 || row.body.split(separator: "\n").count > 4) {
                    Button(expanded.contains(i) ? "收起" : "展开片段") {
                        if !expanded.insert(i).inserted { expanded.remove(i) }
                    }.font(.posMeta).foregroundStyle(Palette.violet)
                }
            }.padding(.bottom, POS.posSpace24)
        }
    }
}
