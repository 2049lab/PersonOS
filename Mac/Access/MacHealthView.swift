import SwiftUI

struct MacHealthView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var groups = [MacHealthStore.Group]()
    @State private var selection: String?
    @State private var days = [Int]()
    @State private var day: Int?
    @State private var rows: [HealthReading] = []
    @State private var selectedRow: String?
    @State private var revision = UUID()
    @State private var error: String?
    @State private var loading = true
    private let store = MacHealthStore.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label(String(localized: "Apple 健康"), systemImage: "heart").font(.headline)
                if !groups.isEmpty {
                    let records = groups.reduce(0) { $0 + $1.count }
                    Text(String(localized: "\(groups.count.formatted()) 项 · \(records.formatted()) 条"))
                        .foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button(String(localized: "刷新"), systemImage: "arrow.clockwise") { revision = UUID() }.labelStyle(.iconOnly)
                Button(String(localized: "完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if let error {
                ContentUnavailableView(error, systemImage: "exclamationmark.circle")
            } else if loading {
                Spacer()
                ProgressView()
                Spacer()
            } else if groups.isEmpty {
                Text(String(localized: "本机已无记录")).foregroundStyle(.secondary).onAppear { dismiss() }
            } else {
                HStack(spacing: 0) {
                    List(groups, selection: $selection) { group in
                        LabeledContent(group.name, value: group.count.formatted())
                    }.frame(width: 210)
                    Divider()
                    VStack(spacing: 0) {
                        if let day {
                            HStack {
                                Button(String(localized: "前一天"), systemImage: "chevron.left") { step(1) }
                                    .disabled(day == days.last).labelStyle(.iconOnly)
                                Spacer()
                                Text(day == 0 ? String(localized: "当前资料") : dateLabel(day)).monospacedDigit()
                                Spacer()
                                Button(String(localized: "后一天"), systemImage: "chevron.right") { step(-1) }
                                    .disabled(day == days.first).labelStyle(.iconOnly)
                            }.padding(12)
                        }
                        List(rows, selection: $selectedRow) { row in HealthRowLabel(row: row) }
                    }.frame(width: 248)
                    Divider()
                    if let item = rows.first(where: { $0.id == selectedRow }) {
                        List { HealthRowDetails(row: item) }
                            .id(item.id)
                    } else {
                        ContentUnavailableView(String(localized: "选择一条记录"), systemImage: "list.bullet")
                    }
                }
            }
        }
        .frame(width: 840, height: 550, alignment: .top)
        .task(id: revision) {
            do {
                let items = try await store.groups()
                try Task.checkCancellation()
                groups = items
                error = nil
                if !items.contains(where: { $0.id == selection }) { selection = items.first?.id }
            } catch is CancellationError { return }
            catch { self.error = String(localized: "健康资料库读取失败") }
            loading = false
        }
        .task(id: "\(selection ?? "")-\(revision)") {
            selectedRow = nil
            rows = []
            day = nil
            days = []
            guard let selection else { return }
            do {
                let dates = try await store.dates(selection)
                try Task.checkCancellation()
                days = dates
                day = dates.first
            } catch is CancellationError { return }
            catch { self.error = String(localized: "未能读取日期") }
        }
        .task(id: "\(selection ?? "")-\(day ?? Int.min)-\(revision)") {
            rows = []
            selectedRow = nil
            guard let selection, let day else { return }
            do {
                let samples = try await store.readings(selection, day: day)
                try Task.checkCancellation()
                rows = samples
                selectedRow = samples.first?.id
            } catch is CancellationError { return }
            catch { self.error = String(localized: "无法打开记录") }
        }
    }

    private func dateLabel(_ day: Int) -> String {
        let date = Date(timeIntervalSince1970: Double(day) * 86400)
        return String(date.ISO8601Format().prefix(10)) + " UTC"
    }

    private func step(_ direction: Int) {
        guard let day, let index = days.firstIndex(of: day), days.indices.contains(index + direction) else { return }
        self.day = days[index + direction]
    }
}
