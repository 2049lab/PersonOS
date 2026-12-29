import Foundation

extension ImportFormat {
    enum HealthMetric: String, CaseIterable, Sendable {
        case steps = "HKQuantityTypeIdentifierStepCount"
        case distance = "HKQuantityTypeIdentifierDistanceWalkingRunning"
        case activeEnergy = "HKQuantityTypeIdentifierActiveEnergyBurned"
        case exerciseMinutes = "HKQuantityTypeIdentifierAppleExerciseTime"
        case flights = "HKQuantityTypeIdentifierFlightsClimbed"

        var title: String {
            switch self {
            case .steps: return "步数"
            case .distance: return "步行和跑步距离"
            case .activeEnergy: return "活动能量"
            case .exerciseMinutes: return "锻炼时间"
            case .flights: return "已爬楼层"
            }
        }

        var units: [String] {
            switch self {
            case .steps, .flights: return ["count"]
            case .distance: return ["m", "km", "mi"]
            case .activeEnergy: return ["kcal", "kJ"]
            case .exerciseMinutes: return ["min"]
            }
        }
    }
}

/// SAX callbacks keep only the opted-in daily buckets or current note. No raw health samples are retained.
final class ImportFormatXML: NSObject, XMLParserDelegate {
    typealias Metric = ImportFormat.HealthMetric

    private struct Bucket: Hashable {
        let day: String
        let metric: Metric
        let unit: String
    }

    private let health: Bool
    private let metrics: Set<Metric>
    private let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private var path: [String] = []
    private var elementCount = 0
    private var failure: ImportFormatError?
    private var buckets: [Bucket: (count: Int, total: Decimal)] = [:]
    private var fields: [String: String] = [:]
    private var bytes = 0
    private var notes: [ImportedRecord] = []

    private init(health: Bool, metrics: Set<Metric>) {
        self.health = health
        self.metrics = metrics
    }

    static func read(_ data: Data, health: Bool, days: Int, metrics: Set<Metric>, through: Date?) throws -> [ImportedRecord] {
        if health && (!(1...31).contains(days) || metrics.isEmpty) {
            throw ImportFormatError("请选择至少一项指标和 1 至 31 天的范围。")
        }
        let reader = ImportFormatXML(health: health, metrics: metrics)
        let parser = XMLParser(data: try sanitized(data, health: health))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let complete = parser.parse()
        try Task.checkCancellation()
        guard complete, parser.parserError == nil, reader.failure == nil, reader.path.isEmpty else {
            throw reader.failure ?? ImportFormatError("XML 结构不完整或与所选的导出类型不符。")
        }
        return health ? try reader.daily(days, through: through) : reader.notes
    }

    // Strip only recognized exporter prologues before XMLParser sees any DTD. Forbid entity declarations
    // even if they occur after the prefix or in a nested document. Only UTF-8 XML is accepted.
    private static func sanitized(_ original: Data, health: Bool) throws -> Data {
        let unsafe = ImportFormatError("仅支持 UTF-8 原始导出，不允许自定义 XML 实体或外部引用。")
        guard !original.contains(0), original.range(of: Data("<!ENTITY".utf8)) == nil else { throw unsafe }
        let start = original.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
        let prefix = String(decoding: original.dropFirst(start).prefix(65_536), as: UTF8.self)
        if prefix.hasPrefix("<?xml") {
            guard let end = prefix.range(of: "?>"), prefix[..<end.upperBound].count < 512 else { throw unsafe }
            let declaration = prefix[..<end.upperBound].lowercased()
            if declaration.contains("encoding"),
               declaration.range(of: #"encoding\s*=\s*["']utf-8["']"#, options: .regularExpression) == nil { throw unsafe }
        }
        let marker = Data("<!DOCTYPE".utf8)
        // ENEX can also contain a standard en-note prologue in each note's CDATA.
        let pattern = health ? #"^<!DOCTYPE\s+HealthData\s*\[[^\[\]]*\]\s*>"#
            : #"^<!DOCTYPE\s+(?:en-export|en-note)\s+SYSTEM\s+["']https?://xml\.evernote\.com/pub/(?:evernote-export|enml)[0-9]+\.dtd["']\s*>"#
        var safe = Data(), cursor = 0, count = 0
        while let found = original.range(of: marker, in: cursor..<original.count) {
            count += 1
            guard count <= (health ? 1 : ImportFormat.maxRecords + 1) else { throw unsafe }
            let offset = found.lowerBound
            let head = String(decoding: original.dropFirst(offset).prefix(health ? 65_536 : 512), as: UTF8.self)
            guard let range = head.range(of: pattern, options: .regularExpression) else { throw unsafe }
            let dtd = head[range]
            guard !dtd.contains("%"), !dtd.contains("PUBLIC"), !health || !dtd.contains("SYSTEM"),
                  original.dropFirst(offset).starts(with: dtd.utf8) else { throw unsafe }
            safe.append(original[cursor..<offset])
            safe.append(32)
            cursor = offset + dtd.utf8.count
        }
        if cursor == 0 { return original }
        safe.append(original[cursor...])
        return safe
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes attrs: [String: String]) {
        elementCount += 1
        if Task.isCancelled { parser.abortParsing(); return }
        guard path.count < 48, elementCount <= 1_000_000 else { return stop(parser, ImportFormat.tooLarge) }
        if path.isEmpty, name != (health ? "HealthData" : "en-export") { return stop(parser) }
        path.append(name)
        if health {
            guard path.count == 2, name == "Record", let key = attrs["type"], let metric = Metric(rawValue: key),
                  metrics.contains(metric) else { return }
            guard let unit = attrs["unit"], metric.units.contains(unit), let raw = attrs["value"],
                  raw.utf8.count <= 24, raw.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil,
                  let amount = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")),
                  let stamp = attrs["startDate"], (10...80).contains(stamp.utf8.count) else { return stop(parser) }
            let day = String(stamp.prefix(10))
            let bucket = Bucket(day: day, metric: metric, unit: unit)
            if buckets[bucket] == nil {
                guard buckets.count < 32_768, let date = clock.date(from: day),
                      clock.string(from: date) == day else { return stop(parser) }
            }
            var entry = buckets[bucket] ?? (count: 0, total: Decimal.zero)
            entry.count += 1
            entry.total += amount
            buckets[bucket] = entry
        } else if path.count == 2, name == "note" {
            fields = [:]; bytes = 0
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard !health, path.count == 3, path[1] == "note",
              ["title", "content", "created"].contains(path[2]) else { return }
        bytes += string.utf8.count
        guard bytes <= ImportFormat.maxBytes else { return stop(parser, ImportFormat.tooLarge) }
        fields[path[2], default: ""] += string
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        guard !health else { return }
        guard let text = String(data: data, encoding: .utf8) else { return stop(parser) }
        self.parser(parser, foundCharacters: text)
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { _ = path.popLast() }
        guard !health, path.count == 2, name == "note" else { return }
        let plain = ImportMarkup.plain(fields["content"] ?? "")
        guard !plain.isEmpty else { return }
        let title = fields["title"] ?? "笔记", created = fields["created"] ?? ""
        guard notes.count < ImportFormat.maxRecords else { return stop(parser, ImportFormat.tooLarge) }
        do {
            notes.append(try ImportFormat.notes.record(title, plain, date: ImportFormat.date(created),
                                                       identity: [title, created, plain].joined(separator: "\u{0}")))
        } catch { stop(parser) }
    }

    private func stop(_ parser: XMLParser, _ reason: ImportFormatError = ImportFormatError()) {
        failure = reason
        parser.abortParsing()
    }

    private func daily(_ days: Int, through: Date?) throws -> [ImportedRecord] {
        guard let latest = buckets.keys.map(\.day).max(),
              let last = through ?? clock.date(from: latest) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let first = calendar.date(byAdding: .day, value: 1 - days, to: last) else { throw ImportFormatError() }
        let range = clock.string(from: first)...clock.string(from: last)
        let selected = buckets.keys.filter { range.contains($0.day) }.sorted {
            ($0.day, $0.metric.rawValue, $0.unit) < ($1.day, $1.metric.rawValue, $1.unit)
        }
        return try selected.map { key in
            guard let row = buckets[key] else { throw ImportFormatError() }
            let title = "\(key.day) · \(key.metric.title)"
            let text = "\(title)\n\(row.count) 条记录，原始数值合计 \(row.total) \(key.unit)。多设备记录可能重复，未折算或去重。"
            return try ImportFormat.health.record(title, text, date: clock.date(from: key.day))
        }
    }
}
