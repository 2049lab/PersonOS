import SwiftUI

/// Compare the excerpts delivered by each run, never the candidate previews.
struct RetrievalComparisonView: View {
    let trace: RetrievalLab.Trace
    let baseline: RetrievalLab.Trace?
    let title: String
    let baselineTitle: String

    private func totals(_ name: String, _ run: RetrievalLab.Trace) -> some View {
        HStack {
            Text(name).font(.posTitle)
            Spacer()
            Text(String(localized: "\(String(run.excerpts.count)) 条 · 正文 \(String(run.characters)) 个字符"))
                .monospacedDigit()
        }
    }

    private func position(from previous: Int?, to current: Int?) -> String {
        switch (previous, current) {
        case let (.some(old), .some(new)) where old != new: return "#\(old) → #\(new)"
        case let (.some(old), nil): return "#\(old) · " + String(localized: "移出")
        case let (nil, .some(new)) where baseline != nil: return String(localized: "新增") + " · #\(new)"
        case let (_, .some(new)): return "#\(new)"
        case (nil, nil): return ""
        }
    }

    @ViewBuilder private func passages(_ item: RetrievalLab.Excerpt) -> some View {
        if let quotes = item.quotes {
            ForEach(quotes.indices, id: \.self) { index in
                let quote = quotes[index]
                let speaker = quote.role == "user" ? String(localized: "我") : item.source
                HStack(alignment: .firstTextBaseline, spacing: POS.posSpace8) {
                    Text(speaker + " · " + String(quote.index + 1))
                        .font(.posMeta).monospacedDigit().foregroundStyle(Color.hint)
                        .frame(width: 100, alignment: .leading)
                    Text(quote.text).fixedSize(horizontal: false, vertical: true)
                }
            }
        } else if let text = item.excerpt {
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func excerpt(_ item: RetrievalLab.Excerpt, from previous: Int?, to current: Int?,
                         previousItem: RetrievalLab.Excerpt? = nil) -> some View {
        VStack(alignment: .leading, spacing: POS.posSpace4) {
            HStack(alignment: .firstTextBaseline, spacing: POS.posSpace12) {
                Text(item.title).font(.posTitle)
                Spacer()
                Text(position(from: previous, to: current)).monospacedDigit().fixedSize()
                    .foregroundStyle(current == nil ? Color.hint : POS.posTextAccent)
            }
            passages(item)
            if let previousItem, previousItem != item {
                DisclosureGroup(baselineTitle + " · " + String(localized: "对照摘录")) {
                    passages(previousItem)
                }.foregroundStyle(Color.hint)
            }
            Text(item.source + " · " + String(item.at.prefix(10)))
                .font(.posMeta).monospacedDigit().foregroundStyle(Color.hint)
        }
    }

    var body: some View {
        let prior = baseline?.excerpts ?? []
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            VStack(alignment: .leading, spacing: POS.posSpace4) {
                if let baseline { totals(baselineTitle, baseline).foregroundStyle(Color.hint) }
                totals(title, trace)
            }
            if trace.excerpts.isEmpty {
                Text(String(localized: "此方案未返回摘录。")).foregroundStyle(Color.hint)
            } else if baseline != nil {
                if prior.map(\.id) == trace.excerpts.map(\.id) {
                    let same = prior == trace.excerpts
                    Text(same ? String(localized: "两种方案返回的原件、顺序和摘录相同。") :
                        String(localized: "原件和顺序相同，摘录内容不同。")).foregroundStyle(Color.hint)
                } else {
                    Text(String(localized: "名次变化 · \(baselineTitle) → \(title)")).foregroundStyle(Color.hint)
                }
            }
            ForEach(trace.excerpts.indices, id: \.self) { index in
                let item = trace.excerpts[index]
                let old = prior.firstIndex { $0.id == item.id }
                Rule()
                excerpt(item, from: old.map { $0 + 1 }, to: index + 1, previousItem: old.map { prior[$0] })
            }
            ForEach(prior.indices, id: \.self) { index in
                let item = prior[index]
                if !trace.excerpts.contains(where: { $0.id == item.id }) {
                    Rule()
                    excerpt(item, from: index + 1, to: nil)
                }
            }
        }.font(.posControl).textSelection(.enabled)
    }
}
