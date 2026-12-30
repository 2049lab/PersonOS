import SwiftUI

/// A read-only directory of the current projection. Each revision keeps its
/// complete procedure and evidence. A later revision never fills an older gap.
struct ResearchMethods {
    typealias Method = SessionReadings.Method

    struct Series: Identifiable {
        let id: String
        let versions: [Method]
        let preferred: Method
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
        let visible = methods.filter { $0.date < (end ?? .distantFuture) && !$0.refs.isEmpty }
            .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
        series = Dictionary(grouping: visible, by: Key.init).values.compactMap { revisions in
            guard let newest = revisions.first, let oldest = revisions.last else { return nil }
            return Series(id: oldest.id, versions: revisions, preferred: newest)
        }.sorted { ($0.preferred.date, $0.id) > ($1.preferred.date, $1.id) }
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
                MemorySearchField(title: String(localized: "搜索研究方法、步骤或依据"), query: $query, findFocus: findFocus)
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
                        if !method.purpose.isEmpty {
                            section(String(localized: "适用场景")) { Text(verbatim: method.purpose) }
                        }
                        section(String(localized: "操作步骤")) { lines(method.steps, numbered: true) }
                        if !method.checks.isEmpty {
                            section(String(localized: "如何验证")) { lines(method.checks, numbered: false) }
                        }
                        Rule()
                        section(String(localized: "原始依据")) {
                            ForEach(method.refs) { reference in source(reference) }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .font(.posReading).lineSpacing(4).textSelection(.enabled)
                }.scrollBounceBehavior(.basedOnSize).id(method.id)
            } else if methods.series.isEmpty {
                ContentUnavailableView(String(localized: "截至所选日期还没有研究方法"), systemImage: "calendar")
            } else {
                ContentUnavailableView {
                    Label(String(localized: "没有匹配的研究方法"), systemImage: "magnifyingglass")
                } actions: {
                    Button(String(localized: "清除搜索")) { query = "" }.buttonStyle(POSChoice())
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
                    if row.versions.count > 1 { Text(String(localized: "\(row.versions.count.formatted()) 版")).fixedSize() }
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
                Text(String(localized: "自动整理 · 待核对")).fixedSize()
                Spacer(minLength: 0)
                if row.versions.count > 1 {
                    Menu {
                        ForEach(Array(row.versions.enumerated()), id: \.element.id) { index, item in
                            let order = row.versions.count - index
                            let time = item.date.formatted(.dateTime.year().month().day().hour().minute())
                            let title = String(localized: "第 \(order.formatted()) 版 · \(time)")
                            Button { revision = item.id } label: {
                                if item.id == method.id { Label(title, systemImage: "checkmark") }
                                else { Text(verbatim: title) }
                            }
                        }
                    } label: {
                        Label(String(localized: "\(Dates.day(method.date)) · \(row.versions.count.formatted()) 版"), systemImage: "clock.arrow.circlepath")
                    }.menuStyle(.borderlessButton).fixedSize().help(String(localized: "按证据日期切换版本"))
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

    private func lines(_ lines: [String], numbered: Bool) -> some View {
        ForEach(lines.indices, id: \.self) { index in
            HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                Text(numbered ? "\(index + 1)." : "•").font(.posReading.monospacedDigit())
                    .foregroundStyle(POS.posTextMuted).frame(minWidth: 18, alignment: .trailing)
                Text(verbatim: lines[index]).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func source(_ ref: SessionReadings.Reference) -> some View {
        Button { open(ref) } label: {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                HStack {
                    Text(verbatim: ref.agent)
                    Text(ref.date, format: .dateTime.year().month().day().hour().minute()).monospacedDigit()
                    Spacer(minLength: 0)
                    Label(String(localized: "查看原件"), systemImage: "arrow.up.right").foregroundStyle(POS.posTextAccent)
                }.font(.posMeta)
                Text(verbatim: ref.quote).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(POS.posTextSecond).contentShape(Rectangle())
        }.buttonStyle(.plain).help(String(localized: "定位到这段原话"))
    }
}
