import SwiftUI

/// The workers use the same intervals, in seconds, to decide which scopes are due.
struct SyncCadence: Decodable {
    let hi, starred, redoc, agent, backfill, redocBackfill: Int

    static let standard: Self = {
        if let url = Bundle.main.url(forResource: "Kristal/sync_defaults", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let value = try? JSONDecoder().decode(Self.self, from: data) {
            return value
        }
        // Keep local indexing available if the optional importer bundle is damaged.
        return Self(hi: 300, starred: 60, redoc: 900, agent: 300, backfill: 12, redocBackfill: 30)
    }()

    func interval(_ source: WorkerSource) -> Int { source.isChat ? hi : redoc }

    func label(_ source: WorkerSource) -> String {
        let base = "每 \(interval(source) / 60) 分钟"
        return source.isChat ? base + " · 星标每 \(starred / 60) 分钟" : base
    }

    func agentLabel(plugin: Bool = false, minutes: Int? = nil) -> String {
        let label = "每 \(minutes ?? agent / 60) 分钟"
        return plugin ? "每轮对话结束时 · " + label + "复查" : label
    }

    func delay(for source: WorkerSource, report: LibraryConnector.Report, now: TimeInterval) -> Int {
        if report.busy == true && source == .wechat { return 3 }
        if report.busy == true { return source == .redoc ? redocBackfill : backfill }
        let limit = interval(source)
        guard let due = report.nextCheck else { return limit }
        return Int(max(1, min(Double(limit), (due - now).rounded(.up))))
    }
}

struct ConnectorSyncRows: View {
    let frequency: String
    let lastSuccess: Date?
    var notice: String = ""
    var running = false
    var queued = false
    var disabled = false
    let sync: () -> Void
    @State private var requested = false

    private var buttonTitle: String {
        guard requested else { return "立即同步" }
        if queued { return "已排队" }
        return running ? "同步中" : "立即同步"
    }

    var body: some View {
        VStack(spacing: 0) {
            POSFormRow(title: "同步频率", icon: "timer") {
                Text(frequency).foregroundStyle(Color.hint)
            }
            Rule()
            POSFormRow(title: "上次同步", icon: "clock") {
                Text(lastSuccess.map { Self.timestamp.string(from: $0) } ?? "尚未同步")
                    .monospacedDigit().foregroundStyle(Color.hint)
                Button(buttonTitle) {
                    requested = true
                    sync()
                }
                .buttonStyle(POSChoice())
                .disabled(disabled || queued || (requested && running))
                .onChange(of: running || queued) { _, active in
                    if !active { requested = false }
                }
            }
            if !notice.isEmpty {
                Text(notice).font(.posControl).foregroundStyle(Color.hint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, POS.posSpace12)
            }
        }
    }

    private static let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}

struct AgentIntervalRow: View {
    @ObservedObject var sync: AgentSync

    var body: some View {
        POSFormRow(title: "所有 Agent 的复查间隔", icon: "timer") {
            Menu {
                ForEach(AgentSync.intervals, id: \.self) { value in
                    Button("每 \(value) 分钟") { sync.setInterval(value) }
                }
            } label: { Text("每 \(sync.minutes) 分钟") }.frame(width: 132, alignment: .trailing)
        }
    }
}
