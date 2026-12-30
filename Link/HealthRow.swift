import SwiftUI

struct HealthRowLabel: View {
    let row: HealthReading
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.display).monospacedDigit()
            Text([row.start == 0 ? "" : row.date.formatted(date: .abbreviated, time: .shortened), row.source]
                .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
        }.padding(.vertical, 3)
    }
}

struct HealthRowDetails: View {
    let row: HealthReading
    var body: some View {
        HealthRowLabel(row: row)
        if row.start != 0 {
            LabeledContent(String(localized: "开始"), value: row.date.formatted(date: .abbreviated, time: .standard))
            if row.end > row.start {
                LabeledContent(String(localized: "结束"), value: Date(timeIntervalSince1970: row.end).formatted(date: .abbreviated, time: .standard))
            }
        }
        if let fields = row.details {
            ForEach(fields.keys.sorted(), id: \.self) { key in
                LabeledContent(key, value: fields[key] ?? "").textSelection(.enabled)
            }
        }
        if let data = row.document {
            LabeledContent(String(localized: "文档"), value: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
            if let text = String(data: data, encoding: .utf8) {
                Text(text).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        if let files = row.attachments {
            ForEach(files.indices, id: \.self) { index in
                let file = files[index]
                LabeledContent(file.name, value: ByteCountFormatter.string(fromByteCount: Int64(file.data.count), countStyle: .file))
                if file.type.hasPrefix("image/") {
                    #if os(iOS)
                    if let image = UIImage(data: file.data) { Image(uiImage: image).resizable().scaledToFit() }
                    #else
                    if let image = NSImage(data: file.data) { Image(nsImage: image).resizable().scaledToFit() }
                    #endif
                }
            }
        }
        if let points = row.points {
            let columns = (row.columns ?? []).joined(separator: " · ")
            Text(String(localized: "\(points.count.formatted()) 个读数 · \(columns)")).font(.caption)
            ForEach(points.indices, id: \.self) { index in
                Text(points[index].map { String($0) }.joined(separator: " · ")).font(.caption.monospacedDigit())
            }
        }
    }
}
