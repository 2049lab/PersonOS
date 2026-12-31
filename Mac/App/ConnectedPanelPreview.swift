import SwiftUI

/// The review and management screens describe the same scope, including choices
/// hidden by a search and any additional fields the user opted into.
struct ConnectedPanelSummary: View {
    let choices: [ConnectedChoice]
    let options: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            ForEach(ConnectedChoiceGroup.groups(choices)) { group in
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    if !group.id.isEmpty {
                        Text(verbatim: group.id).font(.posControl).foregroundStyle(Color.hint)
                    }
                    let labels = group.rows.map { row in
                        row.detail.isEmpty ? row.name : row.name + " (" + row.detail + ")"
                    }
                    Text(verbatim: labels.joined(separator: HubLabels.separator))
                }
            }
            ForEach(options, id: \.self) { title in
                Label(title, systemImage: "checkmark").font(.posControl)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(POS.posSpace12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
    }
}

struct ConnectedPanelPreview: View {
    let batch: ConnectedBatch
    let choices: [ConnectedChoice]
    let options: [String]
    @State private var expanded: Set<String> = []

    var body: some View {
        HubSheetContent(limit: 108) {
            ConnectedPanelSummary(choices: choices, options: options)
        }
        HubSheetContent(limit: 252) {
            VStack(alignment: .leading, spacing: POS.posSpace16) {
                if let notice = batch.notice, !notice.isEmpty {
                    Text(notice).font(.posControl).foregroundStyle(Color.hint)
                } else if batch.records.isEmpty {
                    Text(String(localized: "当前没有可预览的记录。确认后将同步所选范围内的新记录。"))
                        .foregroundStyle(Color.hint)
                }
                ForEach(batch.records) { record in
                    if record.id != batch.records.first?.id { Rule() }
                    row(record)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ record: ConnectedRecord) -> some View {
        let prefix = record.title + "\n"
        let body = record.text.hasPrefix(prefix) ? String(record.text.dropFirst(prefix.count)) : record.text
        let excerpt = body.prefix(240).split(maxSplits: 4, omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .prefix(4).joined(separator: "\n")
        let showAll = expanded.contains(record.id) || excerpt == body
        return VStack(alignment: .leading, spacing: POS.posSpace4) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: record.title).font(.posTitle).lineLimit(2).help(record.title)
                Spacer(minLength: POS.posSpace8)
                if let date = record.date {
                    Text(date, format: .dateTime.year().month().day().hour().minute())
                        .font(.posMeta).foregroundStyle(Color.hint).fixedSize()
                }
            }
            if !body.isEmpty && body != record.title {
                Text(verbatim: showAll ? body : excerpt + "…").font(.posControl).foregroundStyle(Color.hint)
                if excerpt != body {
                    Button(showAll ? String(localized: "收起") : String(localized: "展开全文")) {
                        if showAll { expanded.remove(record.id) } else { expanded.insert(record.id) }
                    }.buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}
