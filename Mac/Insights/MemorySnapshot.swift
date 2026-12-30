import Foundation
import SwiftUI

/// Review data stays in this sheet and never becomes an actionable memory.
struct MemorySnapshot: Decodable, Identifiable {
    enum Kind: String, CaseIterable, Decodable {
        case goal, project, cognition, person, profile, knowledge
        var name: String {
            switch self {
            case .goal: String(localized: "目标")
            case .project: String(localized: "项目")
            case .cognition: String(localized: "认知")
            case .person: String(localized: "人物")
            case .profile: String(localized: "画像")
            case .knowledge: String(localized: "知识")
            }
        }
    }
    struct Entity: Decodable, Identifiable {
        let id, name: String
        let kind: Kind
        let cardID, level: String?
    }
    struct Evidence: Decodable, Identifiable {
        let id, channel, role, title, excerpt: String
        let at: String?
    }
    struct Claim: Decodable, Identifiable {
        struct Link: Decodable, Hashable { let to, label: String; let kind: String? }
        struct Metric: Decodable { let name, value, unit, period: String }
        let id, subject, owner, state, text, caveat: String
        let links: [Link]
        let refs: [String]
        let replaces, horizon, at: String?
        struct ProjectGoal: Decodable {
            let setBy, period, validity: String
            var label: String {
                let actor = switch setBy {
                case "self": String(localized: "本人")
                case "team": String(localized: "团队")
                default: String(localized: "制定方未核实")
                }
                return String(localized: "当时的项目目标 · \(actor) · \(period) · 现行性未核")
            }
        }
        let projectGoal: ProjectGoal?
        let metric: Metric?
        var attribution: String {
            switch owner {
            case "self": String(localized: "本人侧")
            case "team": String(localized: "团队")
            case "material": String(localized: "资料")
            case "unknown": String(localized: "推断")
            default: String(localized: "待核")
            }
        }
    }
    let version: Int
    let scopeID: String
    let entities: [Entity]
    let claims: [Claim]
    let evidence: [Evidence]
    var id: String { scopeID }

    func outline(_ visible: [Claim]) -> [(item: Entity, depth: Int)] {
        let valid = Set(visible.map(\.subject))
        let goals = entities.filter { valid.contains($0.id) && $0.kind == .goal }
        let prior = Set(visible.compactMap(\.replaces))
        var children = [String: [String]](), nested = Set<String>()
        for claim in visible where !prior.contains(claim.id) {
            for link in claim.links where link.kind == "child" {
                children[claim.subject, default: []].append(link.to)
                nested.insert(link.to)
            }
        }
        let lookup = Dictionary(uniqueKeysWithValues: goals.map { ($0.id,$0) })
        var result: [(Entity, Int)] = [], visited = Set<String>()
        var stack = (goals + goals.filter { !nested.contains($0.id) }).reversed().map { ($0.id, 0) }
        while let (key, depth) = stack.popLast() {
            guard let item = lookup[key], visited.insert(key).inserted else { continue }
            result.append((item, depth))
            for child in (children[key] ?? []).reversed() { stack.append((child, depth + 1)) }
        }
        return result
    }

    static func read(_ url: URL) throws -> Self {
        let resource = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard resource.isRegularFile == true, let size = resource.fileSize, size <= 16_777_216 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let ids = Set(file.entities.map(\.id)), refs = Set(file.evidence.map(\.id))
        let keys = Set(file.claims.map(\.id))
        guard file.version == 1, !file.scopeID.isEmpty, !ids.isEmpty,
              ids.count == file.entities.count, keys.count == file.claims.count,
              refs.count == file.evidence.count, Set(file.claims.map(\.subject)) == ids,
              file.claims.allSatisfy({ c in
                  !c.refs.isEmpty && refs.isSuperset(of: c.refs) &&
                  c.links.allSatisfy { ids.contains($0.to) } &&
                  (c.replaces.map { keys.contains($0) && $0 != c.id } ?? true)
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return file
    }

    func visible(excluding channel: String, through day: String) -> [Claim] {
        let absent = Set(evidence.filter { $0.channel == channel }.map(\.id))
        var invalid = Set(claims.filter { !absent.isDisjoint(with: $0.refs) }.map(\.id))
        var neighbors = [String: [String]]()
        for claim in claims {
            guard let other = claim.replaces else { continue }
            neighbors[claim.id, default: []].append(other)
            neighbors[other, default: []].append(claim.id)
        }
        var queue = Array(invalid)
        while let key = queue.popLast() {
            for next in neighbors[key] ?? [] where invalid.insert(next).inserted { queue.append(next) }
        }
        return claims.filter {
            !invalid.contains($0.id) && (day.isEmpty || ($0.at ?? "~") <= day)
        }
    }
}

struct MemorySnapshotView: View {
    typealias Snapshot = MemorySnapshot
    let snapshot: Snapshot
    let close: () -> Void
    var displayChannel: (String) -> String = { $0 }
    var openCard: ((String) -> Void)?
    @State private var kind: Snapshot.Kind = .goal
    @State private var selected = ""
    @State private var excluded = ""
    @State private var day = ""
    @State private var back: [String] = []

    // Only the enumerated level, state and horizon fields in a v1 snapshot are labels.
    // Names, claims, relationship descriptions, excerpts and metric units belong to the author.
    private static func tag(_ value: String) -> String {
        switch value {
        case "意愿": String(localized: "意愿")
        case "探索": String(localized: "探索")
        case "计划": String(localized: "计划")
        case "行动": String(localized: "行动")
        case "决定": String(localized: "决定")
        case "否决": String(localized: "否决")
        case "未做": String(localized: "未做")
        case "达成": String(localized: "达成")
        case "判断": String(localized: "判断")
        case "线索": String(localized: "线索")
        case "分工": String(localized: "分工")
        case "资料": String(localized: "资料")
        case "长期": String(localized: "长期")
        case "年度": String(localized: "年度")
        case "阶段": String(localized: "阶段")
        case "项目": String(localized: "项目")
        case "未定": String(localized: "未定")
        case "生活": String(localized: "生活")
        case "方向": String(localized: "方向")
        case "能力": String(localized: "能力")
        case "结果": String(localized: "结果")
        default: value
        }
    }

    private static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static func displayDay(_ value: String) -> String {
        guard let date = isoDay.date(from: value), isoDay.string(from: date) == value else { return value }
        return date.formatted(.dateTime.year().month().day())
    }

    private func go(_ item: Snapshot.Entity, from: String?) {
        if let from { back.append(from) }
        selected = item.id
        kind = item.kind
    }

    var body: some View {
        let visible = snapshot.visible(excluding: excluded, through: day)
        let ids = Set(visible.map(\.subject))
        let lookup = snapshot.entities.filter { ids.contains($0.id) }
        let outline = snapshot.outline(visible)
        let directory = kind == .goal ? outline.map(\.item) : lookup.filter { $0.kind == kind }
        let active = directory.first { $0.id == selected } ?? directory.first
        let index = Dictionary(uniqueKeysWithValues: snapshot.evidence.map { ($0.id,$0) })
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(String(localized: "记忆预览")).font(.title2.bold())
                Text(String(localized: "只读 · 未写入")).foregroundStyle(.secondary)
                Spacer()
                Picker(String(localized: "视角"), selection: $kind) {
                    ForEach(Snapshot.Kind.allCases, id: \.self) { Text($0.name).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 470)
                Button(String(localized: "关闭"), action: close).keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker(String(localized: "截至"), selection: $day) {
                    Text(String(localized: "全部，含未注明日期")).tag("")
                    ForEach(Set(snapshot.claims.compactMap(\.at)).sorted().reversed(), id: \.self) { Text(Self.displayDay($0)).tag($0) }
                }.fixedSize()
                Picker(String(localized: "模拟移除"), selection: $excluded) {
                    Text(String(localized: "不移除")).tag("")
                    ForEach(Set(snapshot.evidence.map(\.channel)).sorted(), id: \.self) { Text(displayChannel($0)).tag($0) }
                }.fixedSize()
                Spacer()
                Text(String(localized: "\(lookup.count.formatted()) 个对象 · \(visible.count.formatted()) 条陈述")).foregroundStyle(.secondary).monospacedDigit()
            }
            HStack(alignment: .top, spacing: 20) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(directory) { item in
                            Button {
                                go(item, from: nil)
                                back.removeAll()
                            } label: {
                                let depth = outline.first { $0.item.id == item.id }?.depth ?? 0
                                Text(item.name).multilineTextAlignment(.leading)
                                    .fontWeight(kind == .goal && depth == 0 ? .semibold : .regular)
                                    .padding(.leading, CGFloat(min(depth, 3)) * 14)
                                    .padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(item.id == active?.id ? Color.accentColor.opacity(0.13) : .clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 212)
                Divider()
                if let item = active {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let last = back.last, let prev = lookup.first(where: { $0.id == last }) {
                                Button { back.removeLast(); go(prev, from: nil) } label: {
                                    Label(prev.name, systemImage: "chevron.left")
                                }.buttonStyle(.link)
                            }
                            Text([item.level.map(Self.tag), item.name].compactMap { $0 }.joined(separator: " · ")).font(.title2.weight(.medium)).textSelection(.enabled)
                            if let id = item.cardID, let openCard {
                                Button(String(localized: "查看本机知识卡")) { openCard(id) }
                            }
                            let historical = Set(visible.compactMap(\.replaces))
                            ForEach(visible.filter { $0.subject == item.id }) { c in
                                section(c, item, historical.contains(c.id), lookup, index)
                            }
                            let incoming = visible.filter { c in
                                !historical.contains(c.id) && c.links.contains { $0.to == item.id }
                            }
                            if !incoming.isEmpty {
                                Text(String(localized: "还在哪里用到")).font(.headline)
                                ForEach(incoming) { c in
                                    if let from = lookup.first(where: { $0.id == c.subject }) {
                                        Button { go(from, from: item.id) } label: {
                                            Text(from.name + "  ·  " + c.text).lineLimit(2).multilineTextAlignment(.leading)
                                        }.buttonStyle(.link)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 14)
                    }.id(item.id)
                } else {
                    ContentUnavailableView(String(localized: "这一范围没有相关依据"), systemImage: "doc.text.magnifyingglass")
                }
            }
        }.padding(24)
        .onAppear { if !snapshot.entities.contains(where: { $0.kind == kind }) { kind = snapshot.entities.first?.kind ?? .goal } }
        .onChange(of: day) { back.removeAll() }
        .onChange(of: excluded) { back.removeAll() }
    }

    private func section(_ c: Snapshot.Claim, _ item: Snapshot.Entity, _ prior: Bool,
                         _ lookup: [Snapshot.Entity], _ index: [String: Snapshot.Evidence]) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            let badges = [prior ? String(localized: "曾经") : nil, c.at.map(Self.displayDay) ?? String(localized: "含未注明日期的材料"),
                          c.attribution, c.horizon.map(Self.tag), Self.tag(c.state)]
            Text(badges.compactMap { $0 }.joined(separator: "   ·   ")).font(.callout).foregroundStyle(.secondary)
            if let goal = c.projectGoal {
                Text(goal.label).font(.callout.weight(.medium))
            }
            Text(c.text).font(.system(size: 16)).lineSpacing(5).textSelection(.enabled)
            if let m = c.metric {
                Text([m.name, m.value, m.unit, m.period].joined(separator: "  ")).font(.headline)
            }
            if !c.caveat.isEmpty {
                Text(c.caveat).foregroundStyle(.secondary).lineSpacing(4).textSelection(.enabled)
            }
            ForEach(c.links.indices, id: \.self) { i in
                let link = c.links[i]
                if let next = lookup.first(where: { $0.id == link.to }) {
                    Button { go(next, from: item.id) } label: {
                        Text(link.label + "  →  " + next.name).multilineTextAlignment(.leading)
                    }.buttonStyle(.link)
                }
            }
            DisclosureGroup(String(localized: "核对 \(c.refs.count.formatted()) 处依据")) {
                ForEach(c.refs, id: \.self) { key in
                    if let e = index[key] {
                        VStack(alignment: .leading, spacing: 6) {
                            Text([e.at.map(Self.displayDay), displayChannel(e.channel), e.title, key].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            Text(e.excerpt).lineSpacing(4).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                    }
                }
            }
            Divider().padding(.top, 5)
        }
    }
}
