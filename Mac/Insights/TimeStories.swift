import Foundation
import SwiftUI
import os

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
        var name: String
        let title: String
        var body: String
        let phase, source, note: String
        let original: String?
        let child, head: String?
        var offset: Int? = nil
        let at: Double
    }
    let status: String
    let step, stamp: String?
    let stats: [String: Int]?
    let items: [Entry]?
    var steps: [Step]?
    var linked: [Entry]? = nil
    var axis: [ContextSpan]? = nil
    var density: [ContextDay]? = nil
    var groups: [EvolutionGroup]? = nil
    var reflections: [MemoryReflection]? = nil
    let more: Bool?
    var reviews: [DecisionTopic]? = nil
    var displayName: String? = nil
    var attribution: AttributionPage? = nil
    var conversation: [AttributionPage.Evidence]? = nil
    var personRevision: String? = nil
}

// The reader supplies source lists and media badges as structured, delimited metadata.
// Keep their wire values and all original body text, titles and excerpts intact.
private enum StoryMetadata {
    static func sources(_ value: String) -> String {
        value.components(separatedBy: " · ").map(DesktopLabels.source).joined(separator: " · ")
    }

    static func count(_ value: String, suffix: String) -> String? {
        guard value.hasSuffix(suffix), let amount = Int(value.dropLast(suffix.count)), amount >= 0 else { return nil }
        return amount.formatted()
    }

    static func media(_ component: String) -> String {
        switch component {
        case "本机识别": return String(localized: "本机识别")
        case "无法读取画面": return String(localized: "无法读取画面")
        case "图片描述": return String(localized: "图片描述")
        case "画面文字": return String(localized: "画面文字")
        case "暂无描述或画面文字": return String(localized: "暂无描述或画面文字")
        case "文件创建时间": return String(localized: "文件创建时间")
        case "文件时间": return String(localized: "文件时间")
        default:
            if let amount = count(component, suffix: " 帧") { return String(localized: "\(amount) 帧") }
            if let amount = count(component, suffix: " 段语音") { return String(localized: "\(amount) 段语音") }
            let frame = " 秒处单帧"
            if component.hasSuffix(frame) {
                let seconds = String(component.dropLast(frame.count))
                if Double(seconds) != nil { return String(localized: "\(seconds) 秒处单帧") }
            }
            return component
        }
    }
}

private extension StoryReply.Entry {
    var displayNames: String {
        if id.hasPrefix("video:") {
            return names.components(separatedBy: " · ").map(StoryMetadata.media).joined(separator: " · ")
        }
        return StoryMetadata.sources(names)
    }

    func displaySummary(for storyKind: String?) -> String? {
        guard let summary else { return nil }
        // These two atlas annotations surround, but are not part of, the generated narrative.
        if storyKind == "goal" {
            let notice = "本人明确表达过的目标，完成情况需结合后续证据核对。"
            guard summary.hasPrefix(notice + "\n") else { return summary }
            return String(localized: "本人明确表达过的目标，完成情况需结合后续证据核对。") + String(summary.dropFirst(notice.count))
        }
        if storyKind == "thread", let line = summary.lastIndex(of: "\n") {
            let footer = summary[summary.index(after: line)...].components(separatedBy: " · ")
            guard footer.count == 2, let events = StoryMetadata.count(footer[0], suffix: " 件事"),
                  let sources = StoryMetadata.count(footer[1], suffix: " 种活动来源") else { return summary }
            return String(summary[...line]) + String(localized: "\(events) 件事 · \(sources) 种活动来源")
        }
        guard id.hasPrefix("video:") else { return summary }
        // An atlas video summary contains only the worker’s fixed accuracy and timing notices.
        let prefix = "本机视觉模型解读 · 转写与画面文字可能有误。按原片时间核对。"
        guard summary.hasPrefix(prefix) else { return summary }
        let heading = String(localized: "本机视觉模型解读 · 转写与画面文字可能有误。按原片时间核对。")
        let labels = summary.dropFirst(prefix.count).split(separator: " ").map { token -> String in
            let part = String(token)
            return switch part {
            case "日期取自文件创建时间，拍摄日期未确认。": String(localized: "日期取自文件创建时间，拍摄日期未确认。")
            case "原片没有音轨。": String(localized: "原片没有音轨。")
            case "未识别出可转写的语音。": String(localized: "未识别出可转写的语音。")
            default: part
            }
        }
        return ([heading] + labels).joined(separator: " ")
    }
}

private extension StoryReply.Step {
    var displayNote: String {
        if phase == "video" {
            let prefix = "画面采样  "
            guard note.hasPrefix(prefix) else { return note }
            let times = String(note.dropFirst(prefix.count))
            return String(localized: "画面采样  \(times)")
        }
        if child != nil {
            return note.components(separatedBy: " · ").map { part in
                if part == "本人原话" { return String(localized: "本人原话") }
                if let amount = StoryMetadata.count(part, suffix: " 段证据") {
                    return String(localized: "\(amount) 段证据")
                }
                return DesktopLabels.source(part)
            }.joined(separator: " · ")
        }
        if phase.isEmpty, name == "照片" || name == "视频" {
            return note.components(separatedBy: " · ").map(StoryMetadata.media).joined(separator: " · ")
        }
        return note
    }
}

enum StoryWorker {
    struct Manual: Encodable, Sendable, Equatable {
        let id, title, summary: String
        let at: Double
    }

    struct Request: Encodable, Sendable {
        let action: String
        let mode: Int
        let query: String
        let id: String?
        let offset: Int
        let excluded: [String]?
        let start, end: Double?
        let newest: Bool
        var manual: [Manual]? = nil
        var attribution: AttributionChange? = nil
    }
    // Publishing, direct reads and literal-only checks use independent short-lived workers.
    private static let readers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.personos.local.story-readers"
        queue.maxConcurrentOperationCount = 2
        return queue
    }()

    static func call(_ action: String, mode: Int = 0, query: String = "", id: String? = nil,
                     offset: Int = 0, excluded: [String]? = nil, interval: DateInterval? = nil,
                     newest: Bool = false, literalOnly: Bool = false,
                     manual: [Manual]? = nil, attribution: AttributionChange? = nil) async throws -> StoryReply {
        try Task.checkCancellation()
        let writer = action == "sync" || action == "reflect" || attribution != nil
        let request = Request(action: action, mode: mode, query: query, id: id, offset: offset,
                              excluded: excluded, start: interval?.start.timeIntervalSince1970,
                              end: interval?.end.timeIntervalSince1970, newest: newest, manual: manual,
                              attribution: attribution)
        if !literalOnly, id == nil, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           ["question", "list", "library", "phone_library", "facet", "threads", "phone_threads",
            "phone_originals", "manual"].contains(action) {
            do {
                return try await LocalStore.shared.vectors.story(request: request)
            } catch is LocalFailure {
                try Task.checkCancellation()
                // A missing optional reader must not prevent the ordinary scoped list from opening.
                if action == "manual" { throw LocalFailure(String(localized: "本机记忆检索暂时不可用。")) }
            }
        }
        let job = Process()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let execute: @Sendable () -> Void = {
                    continuation.resume(with: Result {
                        try run(request, job: job, cancelled: cancelled)
                    })
                }
                if writer {
                    DispatchQueue.global(qos: .utility).async(execute: execute)
                } else {
                    readers.addOperation(execute)
                }
            }
        } onCancel: {
            // Allow an in-flight index or reflection write to reach its checkpoint.
            guard !writer else { return }
            cancelled.withLock { $0 = true }
            if job.isRunning { job.terminate() }
        }
    }

    private static func run(_ request: Request, job: Process,
                            cancelled: OSAllocatedUnfairLock<Bool>) throws -> StoryReply {
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        let background = ["sync", "reflect", "status"].contains(request.action)
        let binary = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.deletingLastPathComponent()
        let fixture = binary.appendingPathComponent("Resources/Kristal/stories.py")
        let script = Bundle.main.url(forResource: "stories", withExtension: "py", subdirectory: "Kristal")
            ?? (FileManager.default.fileExists(atPath: fixture.path) ? fixture :
                binary.deletingLastPathComponent().appendingPathComponent("Resources/Kristal/stories.py"))
        let helper = binary.deletingLastPathComponent().appendingPathComponent("Helpers/PersonOSVision")
        let input = Pipe(), output = Pipe()
        job.executableURL = WorkerRuntime.python(for: script)
        job.arguments = ["-IB", script.path, Library.support.path, Library.kristal.path, Library.media.path, helper.path]
        job.currentDirectoryURL = script.deletingLastPathComponent()
        job.environment = ["HOME": Library.support.path, "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        job.standardInput = input
        job.standardOutput = output
        job.standardError = FileHandle.nullDevice
        job.qualityOfService = background ? .utility : .userInitiated
        let data = try JSONEncoder().encode(request)
        try job.run()
        defer {
            try? input.fileHandleForWriting.close()
            if job.isRunning { job.terminate() }
        }
        // A queued request may also have been cancelled during Process.run().
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try writer.write(contentsOf: data)
        try writer.close()
        let result = try output.fileHandleForReading.readToEnd() ?? Data()
        job.waitUntilExit()
        guard !cancelled.withLock({ $0 }) else { throw CancellationError() }
        guard job.terminationStatus == 0 else { throw LocalFailure(String(localized: "本机建模组件未能完成操作")) }
        return try JSONDecoder().decode(StoryReply.self, from: result)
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
    @Published var findFocus = 0
    private var refreshing: Task<Void, Never>?
    private var pending = false
    private var scheduled: Task<Void, Never>?
    private weak var model: PersonModel?
    var localPeople: Bool { model?.canPresent == true && model?.localAccess.personalHost.remoteView == false }
    @Published private(set) var reflectionRevision = 0
    @Published private(set) var reflectionProgress: String?
    @Published private(set) var reflectionFailed = false
    private var reflecting: Task<Void, Never>?
    private var reflectionStamp: String?

    private func clearReflection() {
        reflecting?.cancel()
        reflecting = nil
        reflectionStamp = nil
        reflectionProgress = nil
        reflectionFailed = false
    }

    /// A model can take much longer than an index refresh. Keep the source check
    /// independent so the app can withdraw a stale view while inference runs.
    private func startReflection() {
        guard let stamp, stamp != reflectionStamp, model?.canPresent == true else { return }
        clearReflection()
        reflectionStamp = stamp
        reflecting = Task { [weak self] in
            // Skip the indicator on quick cache hits and machines without a model.
            let notice = Task { [weak self] in
                try await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, self.stamp == stamp,
                      self.model?.canPresent == true, self.reflectionProgress == nil else { return }
                self.reflectionProgress = String(localized: "本机推演中")
            }
            defer { notice.cancel() }
            var busy = 0
            do {
                while !Task.isCancelled, self?.stamp == stamp, self?.model?.canPresent == true {
                    let reply = try await StoryWorker.call("reflect", id: stamp)
                    guard let self, !Task.isCancelled, self.stamp == stamp,
                          self.model?.canPresent == true else { return }
                    switch reply.status {
                    case "busy", "waiting":
                        busy += 1
                        if busy >= 8 {
                            reflectionStamp = nil  // Yield until the next source check.
                            reflectionProgress = nil
                            return
                        }
                        try await Task.sleep(for: .seconds(4))
                    case "unavailable":
                        reflectionProgress = nil
                        return
                    case "ready" where reply.stamp == stamp, "partial" where reply.stamp == stamp:
                        busy = 0
                        if reply.stats?["total"] != 0 { reflectionRevision += 1 }
                        if reply.status == "ready" {
                            reflectionProgress = nil
                            return
                        }
                        if let done = reply.stats?["completed"], let total = reply.stats?["total"], total > 0 {
                            reflectionProgress = String(localized: "本机推演中 · \(done.formatted())/\(total.formatted())")
                        } else {
                            reflectionProgress = String(localized: "本机推演中")
                        }
                        try await Task.sleep(for: .seconds(1))
                    case "changed":
                        clearReflection()
                        self.stamp = nil
                        refresh()
                        return
                    default:
                        if reply.stamp == stamp, (reply.stats?["completed"] ?? 0) > 0 {
                            reflectionRevision += 1
                        }
                        reflectionProgress = nil
                        reflectionFailed = true
                        return
                    }
                }
            } catch {
                guard let self, !Task.isCancelled, self.stamp == stamp else { return }
                self.reflectionProgress = nil
                self.reflectionFailed = true
            }
        }
    }

    @Published private(set) var attributionRevision = 0

    func attributionChanged(_ edit: AttributionChange) {
        attributionRevision += 1
        if ["assign", "exclude", "automatic", "undo"].contains(edit.operation) {
            retryReflection()
        }
    }

    func retryReflection() {
        clearReflection()
        refresh()
    }

    func schedule(_ owner: PersonModel, after seconds: Int = 2) {
        if owner.localAccess.personalHost.remoteView && owner.localAccess.personalHost.browsing { return }
        model = owner
        if refreshing != nil { pending = true; return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.scheduled = nil
            self?.refresh()
        }
    }

    // Child tabs already verify the current source revision on every read.
    func opened(_ owner: PersonModel) {
        model = owner
        if refreshing == nil { refresh() }
    }

    func conceal() {
        scheduled?.cancel()
        scheduled = nil
        refreshing?.cancel()
        refreshing = nil
        pending = false
        clearReflection()
        stamp = nil
        reviewSelection = ""
        reviewLens = 0
        stats = [:]
    }
    func refresh() {
        guard let model, model.canPresent, !(model.localAccess.personalHost.remoteView && model.localAccess.personalHost.browsing) else { return }
        if refreshing != nil { pending = true; return }
        scheduled?.cancel()
        scheduled = nil
        pending = false
        refreshing = Task {
            defer {
                if !Task.isCancelled {
                    refreshing = nil
                    if model.canPresent { schedule(model, after: pending ? 2 : 90) }
                }
            }
            do {
                let state = try await StoryWorker.call("status")
                guard !Task.isCancelled, model.canPresent else { return }
                if state.status != "ready" {
                    clearReflection()
                    stamp = nil
                    if failed { failed = false }
                }
                let reply = state.status == "ready" ? state : try await StoryWorker.call("sync")
                guard !Task.isCancelled, model.canPresent else { return }
                if reply.status == "ready" {
                    if stamp != reply.stamp { stats = reply.stats ?? [:]; stamp = reply.stamp }
                    startReflection()
                    if failed { failed = false }
                } else if reply.status == "changed" || reply.status == "waiting" {
                    pending = true
                } else { failed = true }
            } catch {
                guard !Task.isCancelled, model.canPresent else { return }
                clearReflection()
                stamp = nil
                failed = true
            }
        }
    }
}

private typealias Palette = POInsightPalette

struct MemorySearchField: View {
    let title: String
    @Binding var query: String
    let findFocus: Int
    var autofocus = false
    @FocusState private var focused: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: POS.posRadiusSmall, style: .continuous)
        HStack(spacing: POS.posSpace8) {
            Image(systemName: "magnifyingglass").foregroundStyle(POS.posTextMuted).accessibilityHidden(true)
            TextField(title, text: $query)
                .textFieldStyle(.plain).focused($focused)
                .onExitCommand {
                    if query.isEmpty { focused = false } else { query = "" }
                }
            if !query.isEmpty {
                POSIconButton(symbol: "xmark.circle.fill", label: String(localized: "清除搜索")) {
                    query = ""
                    focused = true
                }
            } else if !focused {
                Text("⌘F").font(.posMeta).foregroundStyle(POS.posTextMuted).accessibilityHidden(true)
                    .padding(.trailing, POS.posSpace8)
            }
        }
        .font(.posControl).padding(.leading, POS.posSpace12).padding(.trailing, POS.posSpace4)
        .frame(height: POS.posSizeInput)
        .background(POS.posSurfaceSubtle, in: shape)
        .overlay(shape.strokeBorder(focused ? POS.posLineFocus.opacity(POS.posOpacityFocus) : .clear)
            .allowsHitTesting(false))
        .onAppear { if autofocus { focused = true } }
        .onChange(of: findFocus) { focused = true }
    }
}

@MainActor
struct TimeStoriesView: View {
    @ObservedObject var model: TimeStories
    let open: (String) -> Void
    let compose: () -> Void
    let connect: () -> Void
    let prepare: (MemoryEntry) -> Void
    var facet: MemoryFacet?
    var scopeSelection: Binding<MemoryScope>?
    var findFocus: Int?
    var lens = MemoryLens()
    @State private var choice: String?
    @State private var personRevision: String?
    @State private var query = ""
    @State private var rows: [StoryReply.Entry] = []
    @State private var groups: [EvolutionGroup] = []
    @State private var reflections: [MemoryReflection] = []
    @State private var loadedRevision = 0
    @State private var loadedScope = ""
    @State private var selections: [String: String] = [:]
    @State private var more = false
    @State private var loading = true
    @State private var issue = false
    @State private var inventory = false
    @State private var page = 0
    @State private var retry = 0

    private var formal: Bool { model.stats["formal"] == 1 }
    private var intentions: Bool { facet?.category == .goal && scopeSelection?.wrappedValue == .discovered }
    private var evolution: Bool { intentions || (facet == nil && choice == nil) }
    // Keep the order aligned with story_atlas.KINDS and the legacy index.
    private var sections: [(title: String, key: String)] {
        if formal {
            return [
                (String(localized: "主线"), "thread"), (String(localized: "事项"), "matter"), (String(localized: "全部原件"), "total"),
                (String(localized: "目标"), "goal"), (String(localized: "人物"), "person"), (String(localized: "视频"), "video"),
                (String(localized: "按天回顾"), "day"), (String(localized: "跨来源主线"), "mixed"), (String(localized: "AI 会话"), "session")
            ]
        }
        return [(String(localized: "跨来源"), "mixed"), (String(localized: "全部主线"), "stories"), (String(localized: "全部原件"), "total"),
                (String(localized: "目标"), "goal"), (String(localized: "人物"), "person")]
    }
    private var mode: Int {
        if let facet, formal || facet.mode == 4 { return facet.mode }
        if let choice, let index = sections.firstIndex(where: { $0.key == choice }) { return index }
        if !formal, model.stats["mixed", default: 0] == 0, model.stats["stories", default: 0] > 0 { return 1 }
        return 0
    }
    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func choose(_ value: Int) {
        guard evolution || value != mode, sections.indices.contains(value) else { return }
        choice = sections[value].key
        reset()
    }

    private var active: StoryReply.Entry? {
        let selected = selections[sections[mode].key]
        return rows.first { $0.id == selected } ?? rows.first
    }
    private var scope: String {
        let section = intentions ? "intentions" : evolution ? "evolution" : sections[mode].key
        return "\(lens.key)/\(model.stamp ?? "")/\(section)/\(term)/\(model.attributionRevision)"
    }
    private var reviewing: Bool { evolution && !intentions }
    private var request: String { "\(scope)/\(page)/\(retry)/\(reviewing ? model.reflectionRevision : 0)" }
    private var currentReflections: [MemoryReflection] { reviewing && scope == loadedScope ? reflections : [] }
    private var showingReflection: Bool {
        !currentReflections.isEmpty && !currentGroups.contains { $0.id == selections["evolution"] }
    }
    private var currentGroups: [EvolutionGroup] { scope == loadedScope ? groups : [] }
    private var activeGroup: EvolutionGroup? {
        currentGroups.first { $0.id == selections["evolution"] } ?? currentGroups.first
    }
    var body: some View {
        let id = request
        POSSplitView(showsDirectory: model.stamp != nil) {
            directory
        } detail: {
            if model.failed || (issue && rows.isEmpty && currentGroups.isEmpty && currentReflections.isEmpty) {
                ContentUnavailableView {
                    Label(String(localized: "暂时无法读取主线"), systemImage: "exclamationmark.circle")
                } actions: {
                    Button(String(localized: "重新读取")) { reset(); model.refresh(); retry += 1 }.buttonStyle(POSChoice())
                }
            } else if model.stamp == nil {
                VStack(spacing: POS.posSpace12) {
                    ProgressView().controlSize(.small)
                    Text(String(localized: "正在本机整理时间线")).font(.posSection)
                    Text(String(localized: "整理期间可以继续使用其他页面")).font(.posBody).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if showingReflection, let stamp = model.stamp {
                ReflectionDetail(stages: currentReflections, stamp: stamp, lens: lens, open: open, refresh: model.refresh)
                    .id(scope)
            } else if evolution, let group = activeGroup, let stamp = model.stamp {
                EvolutionDetail(group: group, stamp: stamp, lens: lens, open: open, refresh: model.refresh,
                                prepareGoal: intentions ? prepare : nil)
                    .id(scope + "/" + group.id)
            } else if !evolution, let entry = active {
                StoryTimeline(entry: entry, mode: mode, stamp: model.stamp ?? "", open: open,
                              invalidated: { model.refresh() }, prepare: prepare, lens: lens, formal: formal,
                              personRevision: personRevision).id("\(lens.key)/\(mode)/\(entry.id)/\(model.stamp ?? "")/\(model.attributionRevision)")
            } else if loading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyState
            }
        }
        .onChange(of: model.stamp) { reset() }
        .onChange(of: model.attributionRevision) { reset() }
        .watchPersonSources(personRevision, stamp: model.stamp) { reset(); retry += 1 }
        .onChange(of: term) { reset() }
        .onChange(of: lens.key) { reset() }
        .task(id: id) { await load(id) }
    }

    @ViewBuilder private var emptyState: some View {
        if !term.isEmpty {
            ContentUnavailableView {
                Label(String(localized: "没有匹配的记录"), systemImage: "magnifyingglass")
            } description: {
                Text(String(localized: "换个关键词，或切换左侧的查看范围。"))
            } actions: {
                Button(String(localized: "清除搜索")) { query = "" }.buttonStyle(POSChoice())
            }
        } else if intentions {
            ContentUnavailableView {
                Label(String(localized: "还没有发现明确的意向"), systemImage: "scope")
            } description: {
                Text(String(localized: "可以换个时间范围，或在手记中写下你打算做的事。"))
            } actions: {
                Button(String(localized: "写手记"), action: compose).buttonStyle(POSChoice())
                Button(String(localized: "查看我保存的目标")) { scopeSelection?.wrappedValue = .saved }.buttonStyle(POSChoice())
            }
        } else if evolution && model.stats["total", default: 0] > 0 {
            ContentUnavailableView {
                Label(String(localized: "暂时没有可梳理的方向"), systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(String(localized: "这段时间的记录还不足以串起你的想法和行动。"))
            } actions: {
                Button(String(localized: "查看主线")) { choose(formal ? 0 : 1) }.buttonStyle(POSChoice())
                Button(String(localized: "查看全部原件")) { choose(2) }.buttonStyle(POSChoice())
            }
        } else if lens.interval != nil {
            ContentUnavailableView(String(localized: "这段时间没有\(sections[mode].title)"),
                                   systemImage: "calendar", description: Text(String(localized: "切换时间范围，或放大到更长的一段。")))
        } else if mode != 2, model.stats["total", default: 0] > 0 {
            ContentUnavailableView {
                let scope = formal ? sections[mode].title : String(localized: "这类主线")
                Label(String(localized: "暂时没有\(scope)"), systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text(String(localized: "可以先浏览时间线里的原件。"))
            } actions: {
                Button(String(localized: "查看全部原件")) { choose(2) }.buttonStyle(POSChoice())
            }
        } else {
            ContentUnavailableView {
                Label(String(localized: "还没有可整理的记录"), systemImage: "clock")
            } description: {
                Text(String(localized: "时间线上的手记、剪藏和对话可以在这里串成主线。"))
            } actions: {
                Button(String(localized: "写手记"), action: compose).buttonStyle(POSChoice(primary: true))
                Button(String(localized: "连接来源"), action: connect).buttonStyle(POSChoice())
            }
        }
    }

    private func reset() {
        personRevision = nil
        page = 0
        rows = []
        groups = []
        reflections = []
        loadedScope = ""
        more = false
        issue = false
        loading = true
    }

    private func load(_ id: String) async {
        guard id == request, let stamp = model.stamp else { return }
        loading = true
        defer { if !Task.isCancelled, id == request { loading = false } }
        do {
            if !term.isEmpty && page == 0 { try await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled, id == request else { return }
            let offset = page * (evolution ? 30 : 50)
            // Only page zero carries the model's reading. A completed batch must not
            // discard directions already loaded on subsequent pages.
            if reviewing, offset > 0, loadedRevision != model.reflectionRevision {
                let first = try await StoryWorker.call("evolution", query: term, interval: lens.interval)
                guard !Task.isCancelled, id == request else { return }
                guard first.status == "ready", first.stamp == stamp else {
                    reset()
                    issue = true
                    model.refresh()
                    return
                }
                updateReflections(first)
                if groups.count > offset { return }
            }
            let local = !evolution && mode == 4 && model.localPeople
            let action = evolution ? "evolution" : (local ? "person_list" : "list")
            let reply = try await StoryWorker.call(action, mode: intentions ? 3 : mode,
                                                   query: term, offset: offset, interval: lens.interval)
            guard !Task.isCancelled, id == request else { return }
            guard reply.status == "ready", reply.stamp == stamp else {
                rows = []
                groups = []
                reflections = []
                more = false
                if reply.status != "failed" { model.refresh() }
                issue = true
                return
            }
            if evolution {
                guard let results = reply.groups, results.allSatisfy({
                    $0.belongs(to: lens.interval) && (!intentions || $0.intention != nil)
                }) else {
                    groups = []
                    reflections = []
                    issue = true
                    return
                }
                if reviewing, offset == 0 { updateReflections(reply) }
                groups = Array(groups.prefix(offset)) + results
                loadedScope = scope
            } else if let items = reply.items {
                if local && (!model.localPeople || (offset > 0 && personRevision != reply.personRevision)) {
                    reset()
                    retry += 1
                    return
                }
                personRevision = reply.personRevision
                rows = Array(rows.prefix(offset)) + items
            } else {
                issue = true
                return
            }
            more = reply.more ?? false
            issue = false
        } catch { if !Task.isCancelled, id == request { issue = true } }
    }

    private func updateReflections(_ reply: StoryReply) {
        var seen = Set<String>()
        reflections = (reply.reflections ?? []).filter { $0.belongs(to: lens.interval) && seen.insert($0.id).inserted }
        loadedRevision = model.reflectionRevision
    }

    private var scopeBar: some View {
        let primary = formal ? [0, 1, 6] : [1, 0, 2]
        let extra = [2, 5, 7, 8]
        let other = !evolution && !primary.contains(mode)
        return HStack(spacing: POS.posSpace4) {
            Button {
                guard !evolution else { return }
                choice = nil
                reset()
            } label: {
                Text(String(localized: "自动梳理")).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                    .frame(height: POS.posSizeButton)
                    .foregroundStyle(evolution ? Palette.violet : Palette.muted)
                    .posSelection(evolution)
            }.buttonStyle(.plain).accessibilityAddTraits(evolution ? .isSelected : [])
            ForEach(primary, id: \.self) { i in
                Button { choose(i) } label: {
                    Text(sections[i].title).lineLimit(1).minimumScaleFactor(0.85).frame(maxWidth: .infinity)
                        .frame(height: POS.posSizeButton)
                        .foregroundStyle(!evolution && mode == i ? Palette.violet : Palette.muted)
                        .posSelection(!evolution && mode == i)
                }.buttonStyle(.plain).accessibilityAddTraits(!evolution && mode == i ? .isSelected : [])
            }
            if formal {
                Menu {
                    ForEach(extra, id: \.self) { i in
                        Button { choose(i) } label: {
                            if mode == i { Label(sections[i].title, systemImage: "checkmark") }
                            else { Text(sections[i].title) }
                        }
                    }
                } label: {
                    HStack(spacing: POS.posSpace4) {
                        if other {
                            Text(sections[mode].title).lineLimit(1).truncationMode(.tail)
                                .frame(maxWidth: 92).help(sections[mode].title)
                        }
                        Image(systemName: other ? "chevron.down" : "ellipsis.circle")
                    }
                    .foregroundStyle(other ? Palette.violet : Palette.muted)
                    .padding(.horizontal, POS.posSpace4)
                    .frame(minWidth: POS.posSizeBadge, minHeight: POS.posSizeButton)
                    .posSelection(other)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(other ? sections[mode].title : String(localized: "更多查看范围"))
                .help(String(localized: "全部原件、视频、跨来源主线和 AI 会话"))
            }
        }.font(.posMeta)
    }

    private var directory: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            let section = sections[mode]
            if let facet, let scopeSelection {
                MemoryScopePicker(facet: facet, selection: scopeSelection)
            } else {
                scopeBar
            }
            MemorySearchField(title: intentions ? String(localized: "查找意向或原话") : evolution ? String(localized: "查找阶段、方向或原话") : String(localized: "查找内容或来源"),
                              query: $query, findFocus: findFocus ?? model.findFocus)
            let chosen = showingReflection ? nil : evolution ? activeGroup?.id : active?.id
            if reviewing, model.reflectionFailed {
                Button(String(localized: "阶段推演未完成，重试")) { model.retryReflection() }
                    .buttonStyle(.plain).font(.posMeta).foregroundStyle(POS.posTextAccent)
            } else if reviewing, let progress = model.reflectionProgress {
                HStack(spacing: POS.posSpace8) {
                    ProgressView().controlSize(.mini)
                    Text(verbatim: progress).font(.posMeta).foregroundStyle(POS.posTextMuted)
                }.padding(.horizontal, POS.posSpace8)
            }
            POSDirectoryRows {
                if !currentReflections.isEmpty {
                    ReflectionRow(count: currentReflections.count, selected: showingReflection) {
                        selections.removeValue(forKey: "evolution")
                    }
                    Rule()
                }
                ForEach(currentGroups) { group in
                    EvolutionRow(group: group, selected: group.id == chosen, goal: intentions) {
                        selections["evolution"] = group.id
                    }
                }
                ForEach(rows) { item in
                    Button { selections[section.key] = item.id } label: {
                        VStack(alignment: .leading, spacing: POS.posSpace4) {
                            Text(verbatim: item.title).font(.posControl.weight(chosen == item.id ? .medium : .regular))
                                .lineLimit(2).help(item.title)
                            HStack(spacing: POS.posSpace4) {
                                Text(verbatim: item.displayNames).lineLimit(1).help(item.displayNames)
                                Spacer(minLength: 0)
                                Text(Date(timeIntervalSince1970: item.at), format: .dateTime.year(.twoDigits).month().day())
                                    .fixedSize()
                            }.font(.posMeta).foregroundStyle(Palette.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(POS.posSpace12)
                            .posSelection(chosen == item.id, sliding: true)
                    }.buttonStyle(POSNavigationButton())
                        .accessibilityAddTraits(chosen == item.id ? .isSelected : [])
                }
                if more {
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if issue {
                        Button(String(localized: "重试加载更多")) { retry += 1 }.buttonStyle(POSChoice())
                    } else {
                        Button(String(localized: "显示更多")) { loading = true; page += 1 }.buttonStyle(POSChoice())
                    }
                }
            }
            .id(scope)
            Rule()
            Button { inventory.toggle() } label: {
                HStack {
                    if !term.isEmpty && loading {
                        ProgressView().controlSize(.small)
                    } else if evolution && (!issue || !currentGroups.isEmpty) {
                        let amount = currentGroups.count.formatted() + (more ? "+" : "")
                        Text(intentions ? String(localized: "\(amount) 个意向") : String(localized: "\(amount) 个方向"))
                            .font(.posTime)
                    } else if !issue || !rows.isEmpty {
                        let count = term.isEmpty && lens.interval == nil && mode != 4 ? model.stats[section.key, default: 0] : rows.count
                        let amount = count.formatted() + ((!term.isEmpty || lens.interval != nil || mode == 4) && more ? "+" : "")
                        Text(String(localized: "\(amount) 条")).font(.posTime)
                    }
                    Spacer(minLength: POS.posSpace4)
                    let segments = model.stats["segments", default: 0].formatted()
                    Text(formal ? String(localized: "\(segments) 段记忆") : String(localized: "整理范围"))
                    Image(systemName: "info.circle")
                }.font(.posMeta).foregroundStyle(Palette.muted).padding(.horizontal, POS.posSpace8)
                    .frame(minHeight: POS.posSizeBadge).contentShape(Rectangle())
            }.buttonStyle(.plain).help(String(localized: "查看原件来源与整理范围"))
                .popover(isPresented: $inventory) { coverage }
        }
    }

    private var sources: [String] {
        model.stats.keys.filter { $0.hasPrefix("source.") }.sorted {
            (model.stats[$0] ?? 0) > (model.stats[$1] ?? 0)
        }
    }
    private var coverage: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            let total = model.stats["total", default: 0]
            let matched = model.stats["native", default: 0]
            let linked = model.stats["linkedSources", default: 0]
            Text(String(localized: "本机原件 · \(total.formatted()) 份")).font(.posSection)
            ForEach(sources, id: \.self) { key in
                let name = String(key.dropFirst("source.".count))
                HStack {
                    Text(DesktopLabels.source(name))
                    Spacer()
                    Text((model.stats[key] ?? 0).formatted()).font(.posTime)
                }.font(.posBody)
            }
            Rule()
            if formal {
                let unmatched = max(0, total - matched).formatted()
                Text(String(localized: "完整整理匹配了 \(matched.formatted()) 份当前原件，另有 \(unmatched) 份可在全部原件查看。"))
            } else {
                Text(String(localized: "\(matched.formatted()) 份有文字内容，可用于关联。"))
            }
            Text(String(localized: "\(linked.formatted()) 份已出现在主线里。"))
            if formal {
                let events = model.stats["matter", default: 0].formatted()
                let threads = model.stats["thread", default: 0].formatted()
                let mixed = model.stats["mixed", default: 0].formatted()
                let scenes = model.stats["scenes", default: 0].formatted()
                let speech = model.stats["speech", default: 0].formatted()
                Text(String(localized: "已整理 \(events) 件事，\(threads) 条主线。\(mixed) 条有多种活动来源。"))
                Text(String(localized: "视频在本机识别，已整理 \(scenes) 段画面和 \(speech) 段转写。"))
                Text(String(localized: "完整索引只反映生成时的记录。刷新会核对来源，新增原件可在洞察里查看，不会自动重写历史主线。"))
                    .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(String(localized: "单帧预览和原始资料可在全部原件查看。")).foregroundStyle(Palette.muted)
            }
        }.font(.posMeta).padding(POS.posSpace20).frame(width: 312)
    }
}

/// Resolve a cited memory again when opened. Its sources may have changed since the answer.
struct StoryTimeline: View {
    let entry: StoryReply.Entry
    let mode: Int
    let stamp: String
    let open: (String) -> Void
    let invalidated: () -> Void
    var prepare: ((MemoryEntry) -> Void)?
    var lens = MemoryLens()
    var formal = false
    var showsLinks = true
    var personRevision: String? = nil
    @State private var linked = [StoryReply.Entry]()
    @State private var newest = false
    @State private var rows: [StoryReply.Step] = []
    @State private var more = false
    @State private var page = 0
    @State private var loading = true
    @State private var failed = false
    @State private var retry = 0
    @State private var source: StoryReply.Entry?
    @State private var pendingDraft: MemoryEntry?
    @State private var expanded: Set<Int> = []
    private let phases = [
        "started": String(localized: "起点"), "continued": String(localized: "后续"), "reference": String(localized: "参考资料"),
        "pending": String(localized: "待定"), "changed": String(localized: "变化"), "uncertain": String(localized: "待核实")
    ]

    private var kind: String? {
        guard mode != 2 else { return nil }
        if let name = entry.kind {
            return ["thread", "matter", "goal", "person"].contains(name) ? name : nil
        }
        switch mode {
        case 0, 7: return "thread"
        case 1: return formal ? "matter" : "thread"
        case 3: return "goal"
        case 4: return "person"
        default: return nil
        }
    }

    private var request: String { "\(stamp)/\(entry.id)/\(mode)/\(lens.key)/\(newest)/\(page)/\(retry)" }

    var body: some View {
        let id = request
        Group {
            if failed {
                ContentUnavailableView {
                    Label(String(localized: "资料已变化或暂时不可用"), systemImage: "clock.badge.exclamationmark")
                } actions: {
                    Button(String(localized: "重新读取")) { restart() }.buttonStyle(POSChoice())
                }
            } else if rows.isEmpty {
                if loading {
                    ProgressView().controlSize(.small)
                } else {
                    Text(String(localized: "暂时没有可查看的片段")).font(.posBody).foregroundStyle(Palette.muted)
                }
            } else {
                timeline
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(item: $source, onDismiss: finishSheet) { row in
            if row.id.hasPrefix("contact:"), personRevision != nil {
                ContactConversation(source: row.id, label: row.names, stamp: stamp)
            } else { sourceSheet(row) }
        }
        .task(id: id) { await load(id) }
    }

    private var sourceSummary: (names: String, amount: Int) {
        // A dated link counts only the shared matters. Its destination shows the
        // entire period, so wait for the last page before reporting that total.
        guard entry.amount > 0, !showsLinks, lens.interval != nil, kind == "goal" || kind == "thread" else {
            return (entry.displayNames, entry.amount)
        }
        guard !more else { return ("", 0) }
        let names = Set(rows.map(\.name)).sorted().map(DesktopLabels.source).joined(separator: " · ")
        return (names, Set(rows.map(\.source)).count)
    }

    private var timeline: some View {
        let sources = sourceSummary
        return VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: entry.title).font(.posSection).lineLimit(2)
                    .help(entry.title).textSelection(.enabled)
                Spacer(minLength: POS.posSpace4)
                if let prepare, let kind {
                    Menu(String(localized: "整理为记忆")) {
                        ForEach(Perspective.visible, id: \.self) { category in
                            Button(category.name, systemImage: category.icon) {
                                prepare(entry.draft(category, kind: kind, steps: rows))
                            }
                        }
                    }.fixedSize().help(String(localized: "选择分类，核对内容后再保存"))
                }
            }
            HStack(spacing: POS.posSpace8) {
                Text(verbatim: sources.names).lineLimit(1).help(sources.names)
                if mode != 2 && sources.amount > 0 { Text(String(localized: "·  \(sources.amount.formatted()) 份原件")).fixedSize() }
                Spacer(minLength: POS.posSpace4)
                if mode == 2, let id = rows.first?.original {
                    Button(String(localized: "打开原件")) { open(id) }.buttonStyle(POSChoice())
                } else if mode != 2 && (rows.count > 1 || more) {
                    Picker(String(localized: "阅读顺序"), selection: Binding(get: { newest }, set: { value in
                        guard value != newest else { return }
                        newest = value
                        restart()
                    })) {
                        Text(String(localized: "从头看")).tag(false)
                        Text(String(localized: "看最近")).tag(true)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.small).fixedSize()
                }
            }.font(.posMeta).foregroundStyle(Palette.muted)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let first = linked.first { relationships(first) }
                    if let summary = entry.displaySummary(for: kind), !summary.isEmpty {
                        Text(verbatim: summary).font(.posBody).lineSpacing(5).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.bottom, POS.posSpace20)
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        step(i, row)
                    }
                    if loading {
                        ProgressView().controlSize(.small)
                    } else if more {
                        Button(mode == 2 ? String(localized: "继续阅读") : newest ? String(localized: "查看更早记录") : String(localized: "查看后续记录")) {
                            loading = true
                            page += 1
                        }.buttonStyle(POSChoice())
                    }
                }
            }.id(newest)
        }
    }

    private func relationships(_ first: StoryReply.Entry) -> some View {
        HStack(spacing: POS.posSpace8) {
            Text(first.kind == "goal" ? String(localized: "关联目标") : String(localized: "关联主线")).font(.posMeta).foregroundStyle(Palette.muted)
                .fixedSize()
            Button { source = first } label: {
                Text(verbatim: first.title).lineLimit(1)
            }.buttonStyle(.plain).foregroundStyle(Palette.violet).help(first.title)
            if linked.count > 1 {
                let moreCount = (linked.count - 1).formatted()
                Menu(String(localized: "另 \(moreCount) 条")) {
                    ForEach(linked.dropFirst()) { other in
                        Button(other.title) { source = other }
                    }
                }.fixedSize()
            }
        }.font(.posControl).padding(.bottom, POS.posSpace12)
    }

    private func sourceSheet(_ row: StoryReply.Entry) -> some View {
        let paired = row.kind == "thread" || row.kind == "goal"
        let target = row.kind == "goal" ? 3 : row.kind == "thread" ? 0 : row.kind == "matter" ? 1 : 2
        let nextPrepare: ((MemoryEntry) -> Void)?
        if prepare == nil { nextPrepare = nil } else { nextPrepare = stageDraft }
        let detail = StoryTimeline(entry: row, mode: target, stamp: stamp,
                                   open: { source = nil; open($0) }, invalidated: invalidate,
                                   prepare: nextPrepare, lens: paired ? lens : MemoryLens(),
                                   formal: formal, showsLinks: false)
        return VStack(spacing: POS.posSpace12) {
            HStack {
                if paired {
                    Text(row.kind == "goal" ? String(localized: "关联目标") : String(localized: "关联主线"))
                    Text(lens.title)
                } else {
                    Text(target == 1 ? String(localized: "完整事项") : String(localized: "原件"))
                }
                Spacer()
                Button(String(localized: "完成")) { source = nil }.keyboardShortcut(.cancelAction)
            }.font(.posControl).foregroundStyle(Palette.muted)
            detail
        }.padding(POS.posSpace24).frame(width: 680, height: 520)
    }

    // Dismiss the current sheet before the editor is presented by the workspace.
    private func stageDraft(_ draft: MemoryEntry) {
        pendingDraft = draft
        source = nil
    }

    private func finishSheet() {
        guard let pendingDraft else { return }
        self.pendingDraft = nil
        if !failed { prepare?(pendingDraft) }
    }

    private func restart() {
        page = 0
        more = false
        rows.removeAll()
        linked.removeAll()
        expanded.removeAll()
        loading = true
        failed = false
        retry += 1
    }

    private func invalidate() {
        rows.removeAll()
        linked.removeAll()
        pendingDraft = nil
        source = nil
        failed = true
        invalidated()
    }

    private func load(_ id: String) async {
        guard id == request else { return }
        loading = true
        defer { if !Task.isCancelled, id == request { loading = false } }
        do {
            let offset = mode == 2 ? page : page * 40
            let result = try await StoryWorker.call(personRevision == nil ? "detail" : "person_detail",
                                                    mode: mode, id: entry.id, offset: offset,
                                                    interval: mode == 2 ? nil : lens.interval, newest: newest)
            guard !Task.isCancelled, id == request else { return }
            guard result.status == "ready", result.stamp == stamp, result.personRevision == personRevision,
                  let steps = result.steps else {
                invalidate()
                return
            }
            if page == 0 && showsLinks && (kind == "thread" || kind == "goal") {
                let counterpart = kind == "thread" ? "goal" : "thread"
                linked = (result.linked ?? []).filter { $0.kind == counterpart && $0.id != entry.id }
            }
            rows = Array(rows.prefix(offset)) + steps
            more = result.more ?? false
        } catch {
            if !Task.isCancelled, id == request { invalidate() }
        }
    }

    private func endpoint(_ index: Int) -> String? {
        guard mode != 2, rows.count > 1 || more else { return nil }
        if index == 0 { return newest ? String(localized: "最近") : String(localized: "起点") }
        if index == rows.count - 1 && !more { return newest ? String(localized: "起点") : String(localized: "最近") }
        return nil
    }

    private func step(_ i: Int, _ row: StoryReply.Step) -> some View {
        let edge = endpoint(i)
        let child = (kind == "thread" || kind == "goal") && row.child != entry.id ? row.child : nil
        let collapsible = mode != 2 && (row.body.utf8.count > 260 || row.body.filter(\.isNewline).count > 4)
        return HStack(alignment: .top, spacing: POS.posSpace12) {
            if mode != 2 {
                VStack(spacing: 0) {
                    Circle().fill(edge == nil ? Palette.line : Palette.violet).frame(width: 8, height: 8).padding(.top, 5)
                    if i < rows.count - 1 || more { Rectangle().fill(Palette.line).frame(width: 1) }
                }
            }
            VStack(alignment: .leading, spacing: POS.posSpace8) {
                if mode != 2 || i == 0 {
                    HStack(spacing: POS.posSpace8) {
                        if let edge {
                            Text(edge).fontWeight(.medium).foregroundStyle(Palette.violet).fixedSize()
                        }
                        if row.phase != "video" {
                            Text(Date(timeIntervalSince1970: row.at), format: .dateTime.year().month().day().hour().minute())
                                .monospacedDigit().lineLimit(1).layoutPriority(1)
                        }
                        let sourceName = DesktopLabels.source(AttributionText.sourceName(row.name))
                        Text(child != nil ? String(localized: "事项") : sourceName).lineLimit(1).help(sourceName)
                        if let label = phases[row.phase], label != edge { Text(label).lineLimit(1) }
                        Spacer(minLength: POS.posSpace4)
                        if let child, !child.isEmpty {
                            Button(String(localized: "展开事项")) {
                                source = .init(id: child, title: row.head ?? row.title, names: row.displayNote,
                                               at: row.at, amount: 0, summary: row.body, kind: "matter")
                            }.buttonStyle(.plain).foregroundStyle(Palette.violet).fixedSize()
                        } else if mode != 2 {
                            Button(String(localized: "查看出处")) {
                                source = .init(id: row.source, title: row.title, names: row.name, at: row.at, amount: 1)
                            }.buttonStyle(.plain).foregroundStyle(Palette.violet).fixedSize()
                        }
                    }.font(.posMeta).foregroundStyle(Palette.muted)
                    if let head = row.head, !head.isEmpty {
                        Text(verbatim: head).font(.posControl.weight(.medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if !row.note.isEmpty { Text(verbatim: row.displayNote).font(.posMeta).foregroundStyle(Palette.muted) }
                }
                Text(verbatim: row.body.isEmpty ? String(localized: "仅有时间和原件记录") : row.body)
                    .font(.posBody).lineSpacing(5).textSelection(.enabled)
                    .lineLimit(collapsible && !expanded.contains(i) ? 6 : nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if collapsible {
                    Button(expanded.contains(i) ? String(localized: "收起") : String(localized: "展开片段")) {
                        if !expanded.insert(i).inserted { expanded.remove(i) }
                    }.buttonStyle(.plain).font(.posMeta).foregroundStyle(Palette.violet)
                }
            }.padding(.bottom, POS.posSpace24)
        }
    }
}
