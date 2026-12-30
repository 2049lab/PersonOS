import SwiftUI

/// Preserve the order of the original, including any out-of-order or continued messages.
struct ReviewUtterance: Identifiable {
    let id: Int
    let who, time, words: String

    // These speaker tags also occur in historical reviews. Keep their raw values for matching.
    static func displayName(_ name: String) -> String {
        switch name {
        case "我": String(localized: "我")
        case "助手": String(localized: "助手")
        case "其他参与者": String(localized: "其他参与者")
        default: name
        }
    }

    static func read(_ text: String) -> [Self] {
        let pattern = #"(?m)^(\d{4}-\d\d-\d\d)T(\d\d:\d\d:\d\d)[0-9.:+Z-]* +(user|assistant|participant) +"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let source = text as NSString
        let matches = expression.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard let first = matches.first else { return [] }
        var rows = [Self]()
        if first.range.location > 0 {
            rows.append(Self(id: -1, who: "", time: "", words: source.substring(to: first.range.location)))
        }
        for (i, match) in matches.enumerated() {
            let role = source.substring(with: match.range(at: 3))
            let who = role == "user" ? "我" : role == "assistant" ? "助手" : "其他参与者"
            let day = source.substring(with: match.range(at: 1)).suffix(5).replacingOccurrences(of: "-", with: "/")
            let time = day + "  " + source.substring(with: match.range(at: 2))
            let start = NSMaxRange(match.range)
            let end = i + 1 == matches.count ? source.length : matches[i + 1].range.location
            let words = source.substring(with: NSRange(location: start, length: end - start))
            rows.append(Self(id: i, who: who, time: time, words: words.trimmingCharacters(in: .newlines)))
        }
        return rows
    }
}

struct DecisionOriginal: View {
    let citation: DecisionCitation
    let stamp: String
    var period: String? = nil
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0
    @State private var bodyText = ""
    @State private var messages = [ReviewUtterance]()
    @State private var raw = false
    private var formatted: Bool { !messages.isEmpty && !raw }
    private var highlight: Int? {
        guard page == 0, !citation.anchor.isEmpty else { return nil }
        return messages.first { $0.words.contains(citation.anchor) }?.id
    }
    @State private var more = false
    @State private var loading = true
    @State private var unavailable = false
    @State private var joined = false

    private var offset: Int { max(0, citation.offset + page + (joined && page > 0 ? 1 : 0)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text(DesktopLabels.source(citation.source)).font(.posTitle)
                Text(Date(timeIntervalSince1970: citation.at), format: .dateTime.year().month().day().hour().minute())
                    .font(.posTime).foregroundStyle(Color.muted)
                Spacer()
                if let id = citation.original, !unavailable && !loading {
                    Button(String(localized: "打开原件")) { open(id) }.buttonStyle(POSChoice())
                }
                POSIconButton(symbol: "xmark", label: String(localized: "关闭原文")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if unavailable {
                ContentUnavailableView(String(localized: "资料已变化，请重新打开"), systemImage: "arrow.clockwise")
            } else if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let period {
                    Text(String(localized: "选中时段为 \(period)。原件上下文可能包含此时段以外的内容。"))
                        .font(.posMeta).foregroundStyle(POS.posTextMuted)
                }
                if !formatted && !citation.anchor.isEmpty && page == 0 && !bodyText.contains(citation.anchor) {
                    ScrollView {
                        Text(verbatim: citation.excerpt).font(.posReading).lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }.frame(maxHeight: 108).padding(12).background(Color.lavender, in: RoundedRectangle(cornerRadius: 10))
                }
                HStack {
                    Text(formatted ? String(localized: "对话上下文") : String(localized: "原件正文")).font(.posMeta).foregroundStyle(Color.muted)
                    if !messages.isEmpty {
                        Button(raw ? String(localized: "按发言人阅读") : String(localized: "查看原始文本")) { raw.toggle() }
                            .font(.posMeta).foregroundStyle(Color.iris)
                    }
                    Spacer()
                    if offset > 0 || more {
                        POSIconButton(symbol: "chevron.left", label: String(localized: "上一段原文")) { page -= 1 }.disabled(offset == 0)
                        let first = (offset + 1).formatted()
                        let last = (offset + 2).formatted()
                        Text(joined && page == 0 ? String(localized: "第 \(first)–\(last) 段") : String(localized: "第 \(first) 段"))
                            .font(.posMeta)
                        POSIconButton(symbol: "chevron.right", label: String(localized: "下一段原文")) { page += 1 }.disabled(!more)
                    }
                }
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if formatted {
                                let target = highlight
                                ForEach(messages) { message in
                                    utterance(message, active: message.id == target)
                                }
                            } else if page == 0, !citation.anchor.isEmpty, let range = bodyText.range(of: citation.anchor) {
                                passage(String(bodyText[..<range.lowerBound]))
                                passage(citation.anchor).background(Color.lavender).id("anchor")
                                passage(String(bodyText[range.upperBound...]))
                            } else { passage(bodyText) }
                        }.textSelection(.enabled).padding(.trailing, 9)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                                if formatted, let highlight { scroll.scrollTo(highlight, anchor: .center) }
                                else if !formatted { scroll.scrollTo("anchor", anchor: .center) }
                            }
                    }.id("\(offset)/\(raw)")
                }
            }
        }.frame(width: 660,height: 526).padding(24).background(Color.white)
            .foregroundStyle(Color.ink).preferredColorScheme(.light)
            .task(id: page) {
                loading = true
                do {
                    let result = try await StoryWorker.call("detail",mode: 2,id: citation.id,offset: offset)
                    guard !Task.isCancelled else { return }
                    guard result.stamp == stamp, result.status == "ready", let row = result.steps?.first else {
                        unavailable = true
                        return
                    }
                    var text = row.body
                    var hasNext = result.more == true
                    // An exact quote can straddle the 8,000-character display boundary.
                    if page == 0, hasNext, !citation.anchor.isEmpty, !text.contains(citation.anchor) {
                        let next = try await StoryWorker.call("detail", mode: 2, id: citation.id, offset: offset + 1)
                        guard !Task.isCancelled else { return }
                        guard next.stamp == stamp, next.status == "ready",
                              let tail = next.steps?.first, tail.source == citation.id else {
                            unavailable = true
                            return
                        }
                        let combined = text + tail.body
                        if combined.contains(citation.anchor) {
                            text = combined
                            hasNext = next.more == true
                            joined = true
                        }
                    }
                    bodyText = text
                    messages = WorkerSource(rawValue: citation.source)?.isChat == false ? [] : ReviewUtterance.read(text)
                    more = hasNext
                    loading = false
                } catch { if !Task.isCancelled { unavailable = true } }
            }
    }
    private func utterance(_ line: ReviewUtterance, active: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !line.time.isEmpty {
                HStack(spacing: 10) {
                    Text(ReviewUtterance.displayName(line.who)).font(.posMeta.weight(.medium)).foregroundStyle(line.who == "我" ? Color.iris : .hint)
                    Text(line.time).font(.posTime).foregroundStyle(Color.muted)
                    if active { Spacer(); Text(String(localized: "引用位置")).font(.posMeta).foregroundStyle(Color.iris) }
                }
            }
            passage(line.words)
        }.padding(12).background(active ? Color.lavender : .clear, in: RoundedRectangle(cornerRadius: 10))
    }

    private func passage(_ text: String) -> some View {
        Text(verbatim: text).font(.posReading).lineSpacing(5).frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct DecisionMatches: View {
    let topic: DecisionTopic
    let stamp: String
    let open: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var matches = [StoryReply.Step]()
    @State private var uncited = false
    @State private var more = false
    @State private var loading = true
    @State private var page = 0
    @State private var failed = false
    @State private var cite: DecisionCitation?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(topic.name).font(.posPage)
                Spacer()
                Toggle(String(localized: "只看未引用"), isOn: $uncited).toggleStyle(.checkbox).font(.posControl)
                    .onChange(of: uncited) { _, _ in
                        matches = []; more = false; page = 0; failed = false; loading = true
                    }
                POSIconButton(symbol: "xmark", label: String(localized: "完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            let terms = topic.terms.joined(separator: String(localized: "、"))
            Text(String(localized: "按原件日期排列  ·  匹配 \(terms)")).font(.posMeta).foregroundStyle(Color.muted)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 13) {
                    ForEach(matches.indices,id: \.self) { i in
                        let row = matches[i]
                        Button {
                            cite = DecisionCitation(id: row.source,title:row.title,source:row.name,at:row.at,
                                                    offset:row.offset ?? 0,original:row.original,anchor:row.head ?? "")
                        } label: {
                            VStack(alignment: .leading, spacing: 7) {
                                HStack {
                                    Text(DesktopLabels.source(row.name)).foregroundStyle(Color.iris)
                                    Text(Dates.day(Date(timeIntervalSince1970: row.at)))
                                    Spacer()
                                    if row.phase == "cited" { Text(String(localized: "已引用")) }
                                    Text(row.head == nil && row.note == "标题" ? String(localized: "标题") : row.note)
                                    Image(systemName: "chevron.right")
                                }.font(.posMeta).foregroundStyle(Color.muted)
                                Text(verbatim: row.title).font(.posTitle).lineLimit(1)
                                Text(verbatim: row.body).font(.posBody).foregroundStyle(Color.hint).lineLimit(3).lineSpacing(3)
                            }.multilineTextAlignment(.leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Rule()
                    }
                    if loading { ProgressView().controlSize(.small) }
                    else if failed { Text(String(localized: "资料已变化，请重新打开")) }
                    else if matches.isEmpty { Text(uncited ? String(localized: "没有找到未引用的相关原件") : String(localized: "没有找到相关原件")) }
                    else if more { Button(String(localized: "查看更多")) { page += 1 }.buttonStyle(POSChoice()) }
                }
            }
        }.frame(width: 672, height: 520).padding(24)
            .background(Color.white).foregroundStyle(Color.ink).preferredColorScheme(.light)
            .sheet(item: $cite) { item in DecisionOriginal(citation: item, stamp: stamp) { id in cite = nil; open(id) } }
            .task(id: "\(uncited)/\(page)") {
                loading = true
                defer { if !Task.isCancelled { loading = false } }
                do {
                    let result = try await StoryWorker.call("related", mode: uncited ? 1 : 0, id: topic.id, offset: matches.count)
                    guard !Task.isCancelled else { return }
                    guard result.stamp == stamp, result.status == "ready" else {
                        matches = []; failed = true; return
                    }
                    matches += result.steps ?? []
                    more = result.more ?? false
                } catch { if !Task.isCancelled { matches = []; failed = true } }
            }
    }
}
