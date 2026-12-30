import AppKit
import SwiftUI

/// An authorized local search hit. The host resolves its opaque ID when opening the original.
struct POEvidence: Identifiable, Sendable {
    let id: String
    let title: String
    let text: String
    let source: String
    let date: Date
}

typealias POInsightSearch = (String) async -> [POEvidence]

struct POReference: Identifiable, Codable, Equatable {
    let id: String
    let title: String
    let source: String
    let date: Date

    var displaySource: String { DesktopLabels.source(source) }
    var displayTitle: String {
        title == "未命名原件" ? String(localized: "未命名原件") : title
    }

    init(_ hit: POEvidence) {
        id = hit.id
        title = hit.title.isEmpty ? "未命名原件" : String(hit.title.prefix(150))
        source = hit.source
        date = hit.date
    }
}

enum POInsightPalette {
    static let ink = POS.posTextMain
    static let muted = POS.posTextMuted
    static let violet = POS.posTextAccent
    static let line = POS.posLineLight
    static let cloud = POS.posSurfaceSubtle
    static let tint = POS.posSurfaceWash
    static let lilac = POS.posEventNote
    static let mint = POS.posEventAudio
    static let peach = POS.posEventClip
    static let honey = POS.posEventChat
    static let sky = POS.posEventImage
}

private typealias Palette = POInsightPalette

/// Writes only on an explicit change. A failed read never replaces an existing archive.
@MainActor
final class POInsightFile<Value: Codable & Sendable>: ObservableObject {
    private(set) var revision = UUID()
    @Published private(set) var value: Value
    @Published private(set) var loaded = false
    private var loading: Task<Value?, Error>?
    @Published var issue: String?
    private let file: URL
    private(set) var readFailure: String?

    init(_ name: String, empty: Value, deferred: Bool = false) {
        let manager = FileManager.default
        let root: URL
        if let custom = ProcessInfo.processInfo.environment["PERSONOS_HOME"], !custom.isEmpty {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            root = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PersonOS", isDirectory: true)
        }
        let file = root.appendingPathComponent("Insights", isDirectory: true).appendingPathComponent(name)
        self.file = file
        value = empty
        if !deferred { finish(Result { try Self.read(file) }) }
    }

    nonisolated private static func read(_ file: URL) throws -> Value? {
        do {
            return try JSONDecoder().decode(Value.self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    func loadIfNeeded() async {
        guard !loaded else { return }
        let task = loading ?? Task.detached(priority: .userInitiated) { [file] in try Self.read(file) }
        loading = task
        let result = await task.result
        guard !loaded else { return }
        loading = nil
        finish(result)
    }

    private func finish(_ result: Result<Value?, Error>) {
        do {
            if let saved = try result.get() { value = saved }
        } catch {
            readFailure = String(localized: "无法读取 \(file.lastPathComponent)。已保留原文件，请检查本地资料后重新打开。")
            issue = readFailure
        }
        loaded = true
    }

    @discardableResult
    func save(_ next: Value) -> Bool {
        guard loaded else { return false }
        if let readFailure { issue = readFailure; return false }
        do {
            let manager = FileManager.default
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            revision = UUID()
            value = next
            issue = nil
            return true
        } catch {
            issue = String(localized: "未能保存。\(error.localizedDescription)")
            return false
        }
    }
}

struct POInsightSymbol: View {
    var icon: String
    var fill: Color
    var side: CGFloat = 44
    var body: some View {
        POIcon(icon: icon, fill: fill, size: side).foregroundStyle(Palette.ink)
    }
}

struct POReferenceLabel: View {
    let reference: POReference
    private var icon: POInsightSymbol {
        let source = reference.source.lowercased()
        if reference.id.hasPrefix("knowledge:") {
            return POInsightSymbol(icon: "books.vertical", fill: Palette.lilac)
        }
        if ["codex","claude","agent","会话","对话"].contains(where: source.contains) {
            return POInsightSymbol(icon: "bubble.left.and.bubble.right", fill: Palette.honey)
        }
        if ["chrome","网页","safari","浏览器","剪藏"].contains(where: source.contains) {
            return POInsightSymbol(icon: "globe", fill: Palette.peach)
        }
        if ["sayver","录音","音频"].contains(where: source.contains) {
            return POInsightSymbol(icon: "waveform", fill: Palette.mint)
        }
        if ["照片","相片","rokit","图片"].contains(where: source.contains) {
            return POInsightSymbol(icon: "photo", fill: Palette.sky)
        }
        return POInsightSymbol(icon: "square.and.pencil", fill: Palette.lilac)
    }
    var body: some View {
        HStack(spacing: 13) {
            icon
            VStack(alignment: .leading, spacing: 7) {
                Text(reference.displayTitle).font(.posControl)
                Text("\(reference.displaySource)  ·  \(reference.date.formatted(.dateTime.month().day()))")
                    .font(.posMeta).foregroundStyle(Palette.muted)
            }
            .lineLimit(1)
            Spacer(minLength: 2)
        }
    }
}

struct POReferenceCards: View {
    let sources: [POReference]
    let open: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 235, maximum: 355), spacing: 14)],
                  alignment: .leading, spacing: 12) {
            ForEach(sources) { ref in
                Button { open(ref.id) } label: {
                    HStack(alignment: .top, spacing: 6) {
                        POReferenceLabel(reference: ref)
                        Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    .padding(14).frame(maxWidth: .infinity, minHeight: 76)
                    .background(.white, in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).stroke(Palette.line))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(String(localized: "打开原件 · \(ref.displayTitle)"))
            }
        }
    }
}

@MainActor
struct POReferencePicker: View {
    let search: POInsightSearch
    var alreadySelected: Set<String>
    var onPick: (POEvidence) -> Void
    @State private var query = ""
    @State private var results: [POEvidence] = []
    @State private var loading = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Text(String(localized: "引用原件")).font(.posSection)
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(POSChoice())
            }
            TextField(String(localized: "按标题或正文查找"), text: $query)
                .textFieldStyle(.roundedBorder).controlSize(.regular)
            if loading {
                Spacer(); ProgressView().controlSize(.small); Spacer()
            } else if results.isEmpty {
                Spacer(); Text(query.isEmpty ? String(localized: "暂无可引用的原件") : String(localized: "未找到匹配原件")).foregroundStyle(Palette.muted); Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(results) { hit in
                            Button {
                                onPick(hit); dismiss()
                            } label: {
                                HStack {
                                    POReferenceLabel(reference: POReference(hit))
                                    Image(systemName: alreadySelected.contains(hit.id) ? "checkmark" : "plus")
                                }.contentShape(Rectangle()).padding(.vertical, 5)
                            }.buttonStyle(.plain).disabled(alreadySelected.contains(hit.id))
                        }
                    }
                }
            }
        }
        .padding(24).frame(width: 525, height: 472)
        .task(id: query) {
            loading = true
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(180)) }
            guard !Task.isCancelled else { return }
            let hits = await search(query.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !Task.isCancelled else { return }
            var seen = Set<String>()
            results = hits.filter { seen.insert($0.id).inserted }
            loading = false
        }
    }
}
