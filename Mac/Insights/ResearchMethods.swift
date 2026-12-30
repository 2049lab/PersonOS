import SwiftUI

/// A read-only directory of the current projection. Each revision keeps its
/// complete procedure and evidence. A later revision never fills an older gap.
struct ResearchMethods {
    typealias Method = SessionReadings.Method

    struct Comparison {
        let previous: Method
        let purposeChanged, stepsChanged, checksChanged: Bool

        var fields: [String] {
            [purposeChanged ? "适用场景" : nil, stepsChanged ? "步骤" : nil,
             checksChanged ? "检查项" : nil].compactMap { $0 }
        }
    }

    struct Series: Identifiable {
        let id: String
        let versions: [Method]
        let preferred: Method

        func tied(_ method: Method) -> Bool {
            versions.filter { $0.date == method.date }.count > 1
        }

        /// ID order breaks presentation ties only. It cannot establish succession.
        func comparison(for method: Method) -> Comparison? {
            guard let index = versions.firstIndex(of: method), index + 1 < versions.count,
                  index == 0 || versions[index - 1].date > method.date else { return nil }
            let previous = versions[index + 1]
            guard method.date > previous.date,
                  index + 2 == versions.count || previous.date > versions[index + 2].date else { return nil }
            return Comparison(previous: previous, purposeChanged: previous.purpose != method.purpose,
                              stepsChanged: previous.steps != method.steps, checksChanged: previous.checks != method.checks)
        }
    }

    private struct Key: Hashable {
        let topic, title: String
        init(_ method: Method) {
            topic = method.topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            title = method.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
    }

    let series: [Series]

    init(_ methods: [Method], before end: Date?) {
        let visible = methods.filter { method in
            method.date < (end ?? .distantFuture) && method.refs.map(\.date).max() == method.date &&
                method.refs.allSatisfy { $0.role == "user" && $0.label.hasPrefix("U") && !$0.quote.isEmpty }
        }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        series = Dictionary(grouping: visible, by: Key.init).values.compactMap { revisions in
            guard let newest = revisions.first, let oldest = revisions.last else { return nil }
            return Series(id: oldest.id, versions: revisions, preferred: newest)
        }.sorted { ($0.preferred.date, $0.id) > ($1.preferred.date, $1.id) }
    }

    /// Upstream cites the whole method. Only an intact matching sentence
    /// earns a line-level link. A substring of a denial cannot earn one.
    static func sources(for field: String, in method: Method) -> [SessionReadings.Reference] {
        func sentence(_ value: String) -> String {
            var text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.last == "。" || text.last == "." { text.removeLast() }
            return text
        }
        let target = sentence(field)
        guard !target.isEmpty else { return [] }
        return method.refs.filter { ref in
            ref.role == "user" && ref.quote.split(whereSeparator: { $0 == "。" || $0.isNewline })
                .contains { sentence(String($0)) == target }
        }
    }

    /// A hit in an older step opens that revision without hiding newer ones.
    func matches(_ query: String) -> [Series] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return series }
        func matchesText(_ text: String) -> Bool { text.localizedStandardContains(term) }
        return series.compactMap { group in
            guard let hit = group.versions.first(where: { version in
                matchesText(version.title) || matchesText(version.topic) || matchesText(version.purpose) ||
                    version.steps.contains(where: matchesText) || version.checks.contains(where: matchesText) ||
                    version.refs.contains { matchesText($0.quote) }
            }) else { return nil }
            return Series(id: group.id, versions: group.versions, preferred: hit)
        }
    }
}

struct ResearchMethodReader: View {
    let methods: ResearchMethods
    let findFocus: Int
    let open: (SessionReadings.Reference) -> Void
    @State private var query = ""
    @State private var selection: String?
    @State private var revision: String?

    var body: some View {
        let rows = methods.matches(query)
        let active = rows.first { $0.id == selection } ?? rows.first
        POSSplitView {
            VStack(spacing: POS.posSpace12) {
                MemorySearchField(title: "搜索研究方法、步骤或依据", query: $query, findFocus: findFocus)
                ScrollViewReader { proxy in
                    POSDirectoryRows {
                        ForEach(rows) { row in
                            directoryRow(row, selected: row.id == active?.id)
                        }
                    }
                    .onChange(of: active?.id, initial: true) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onMoveCommand { key in
                        guard key == .up || key == .down,
                              let index = rows.firstIndex(where: { $0.id == active?.id }) else { return }
                        let next = index + (key == .up ? -1 : 1)
                        if rows.indices.contains(next) { selection = rows[next].id }
                    }
                }
            }
        } detail: {
            if let active {
                let method = active.versions.first { $0.id == revision } ?? active.preferred
                ScrollView {
                    VStack(alignment: .leading, spacing: POS.posSpace20) {
                        heading(active, method)
                        if let comparison = active.comparison(for: method) {
                            differences(comparison)
                        } else if active.tied(method) || method.date != active.versions.last?.date {
                            Text("有记录的证据时间相同，无法判断版本先后。")
                                .font(.posControl).foregroundStyle(POS.posTextSecond)
                        }
                        if !method.purpose.isEmpty {
                            section("适用场景") { detail(method.purpose, in: method) }
                        }
                        section("操作步骤") { lines(method.steps, numbered: true, in: method) }
                        section("如何验证") {
                            if method.checks.isEmpty {
                                Text("这一版未记录检查项。").foregroundStyle(POS.posTextSecond)
                            } else {
                                lines(method.checks, numbered: false, in: method)
                            }
                        }
                        Rule()
                        section("原始依据") {
                            Text("整版引文由会话整理提供。标有原句的项目在对应引文中有相同文字。")
                                .font(.posControl).foregroundStyle(POS.posTextSecond)
                            ForEach(Array(method.refs.enumerated()), id: \.element.id) { index, reference in
                                source(reference, number: index + 1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.posReading).lineSpacing(4).textSelection(.enabled)
                }.scrollBounceBehavior(.basedOnSize).id(method.id)
            } else if methods.series.isEmpty {
                ContentUnavailableView("截至所选日期还没有研究方法", systemImage: "calendar")
            } else {
                ContentUnavailableView {
                    Label("没有匹配的研究方法", systemImage: "magnifyingglass")
                } actions: {
                    Button("清除搜索") { query = "" }.buttonStyle(POSChoice())
                }
            }
        }
        .onChange(of: query) { revision = nil }
        .onChange(of: active?.id) { revision = nil }
    }

    private func directoryRow(_ row: ResearchMethods.Series, selected: Bool) -> some View {
        let method = row.preferred
        return Button { selection = row.id } label: {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                Text(verbatim: method.title).font(.posControl.weight(.medium)).lineLimit(2)
                HStack(spacing: POS.posSpace8) {
                    if !method.topic.isEmpty { Text(verbatim: method.topic).lineLimit(1) }
                    if row.versions.count > 1 { Text("\(row.versions.count) 版").fixedSize() }
                    Spacer(minLength: 0)
                    Text(Dates.day(method.date)).font(.posTime).fixedSize()
                }.font(.posMeta).foregroundStyle(POS.posTextMuted)
            }
            .padding(.horizontal, POS.posSpace12).padding(.vertical, POS.posSpace8)
            .frame(minHeight: POS.posSizeEntry).posSelection(selected, sliding: true)
        }
        .buttonStyle(POSNavigationButton()).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func heading(_ row: ResearchMethods.Series, _ method: ResearchMethods.Method) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack(spacing: POS.posSpace8) {
                Text("自动整理 · 待核对").fixedSize()
                Spacer(minLength: 0)
                if row.versions.count > 1 {
                    Menu {
                        ForEach(Array(row.versions.enumerated()), id: \.element.id) { index, item in
                            let order = row.versions.count - index
                            let time = item.date.formatted(.dateTime.year().month().day().hour().minute())
                            let title = row.tied(item) ? "同刻记录 · \(time)" : "第 \(order) 版 · \(time)"
                            Button { revision = item.id } label: {
                                if item.id == method.id { Label(title, systemImage: "checkmark") }
                                else { Text(verbatim: title) }
                            }
                        }
                    } label: {
                        Label(Dates.day(method.date) + " · \(row.versions.count) 版", systemImage: "clock.arrow.circlepath")
                    }.menuStyle(.borderlessButton).fixedSize().help("按证据日期切换版本")
                } else {
                    Text(Dates.day(method.date)).font(.posTime)
                }
            }.font(.posMeta).foregroundStyle(POS.posTextSecond)
            Text(verbatim: method.title).font(.posPage)
            if !method.topic.isEmpty {
                Text(verbatim: method.topic).font(.posControl).foregroundStyle(POS.posTextSecond)
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            Text(verbatim: title).font(.posTitle)
            content()
        }
    }

    private func differences(_ comparison: ResearchMethods.Comparison) -> some View {
        let old = comparison.previous
        let fields = comparison.fields
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack {
                Text(verbatim: "与 " + Dates.day(old.date) + " 的版本相比")
                Spacer(minLength: 0)
                Button("查看上一版") { revision = old.id }.buttonStyle(.plain).foregroundStyle(POS.posTextAccent)
            }.font(.posControl)
            if fields.isEmpty {
                Text("适用场景、步骤和检查项相同。")
            } else {
                Text(verbatim: fields.joined(separator: "、") + "有变化")
                    .font(.posControl.weight(.medium))
                if comparison.purposeChanged { Text(verbatim: "上版适用场景　" + old.purpose) }
                if comparison.stepsChanged { Text(verbatim: "上版步骤　" + old.steps.joined(separator: " → ")) }
                if comparison.checksChanged {
                    Text(verbatim: "上版检查项　" + (old.checks.isEmpty ? "未记录" : old.checks.joined(separator: "、")))
                }
            }
        }.font(.posControl).foregroundStyle(POS.posTextSecond)
    }

    private func detail(_ text: String, in method: ResearchMethods.Method) -> some View {
        let sources = ResearchMethods.sources(for: text, in: method)
        return VStack(alignment: .leading, spacing: POS.posSpace4) {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
            if sources.isEmpty {
                Text("仅整版依据").font(.posMeta).foregroundStyle(POS.posTextMuted)
            } else {
                HStack(spacing: POS.posSpace8) {
                    ForEach(sources) { source in
                        if let index = method.refs.firstIndex(of: source) {
                            Button("原句 \(index + 1)") { open(source) }
                                .buttonStyle(.plain).foregroundStyle(POS.posTextAccent)
                                .help(source.quote)
                        }
                    }
                }.font(.posMeta)
            }
        }
    }

    private func lines(_ lines: [String], numbered: Bool, in method: ResearchMethods.Method) -> some View {
        ForEach(lines.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                Text(numbered ? "\(index + 1)." : "•").font(.posReading.monospacedDigit())
                    .foregroundStyle(POS.posTextMuted).frame(minWidth: 18, alignment: .trailing)
                detail(lines[index], in: method)
            }
        }
    }

    private func source(_ ref: SessionReadings.Reference, number: Int) -> some View {
        Button { open(ref) } label: {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack {
                    Text("引文 \(number)")
                    Text(verbatim: ref.agent)
                    Text(ref.date, format: .dateTime.year().month().day().hour().minute()).monospacedDigit()
                    Spacer(minLength: 0)
                    Label("查看原件", systemImage: "arrow.up.right").foregroundStyle(POS.posTextAccent)
                }.font(.posMeta)
                Text(verbatim: ref.quote).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(POS.posTextSecond).contentShape(Rectangle())
        }.buttonStyle(.plain).help("定位到这段原话")
    }
}
