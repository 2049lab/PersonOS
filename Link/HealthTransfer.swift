import Foundation

/// The source cannot supply a total record count. Progress tracks exhausted type cursors.
struct HealthSyncProgress: Codable, Equatable, Sendable {
    let completed: Int
    let total: Int
    let changes: Int

    var valid: Bool { (1...1024).contains(total) && (0...total).contains(completed) && changes >= 0 }
}

/// Owner-only records. Never project these into LinkedItem, journal or agent context.
struct HealthReading: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let start: Double
    let end: Double
    var source: String
    var value: String
    var number: Double?
    var unit: String?
    var details: [String: String]?
    var columns: [String]?
    var points: [[Double]]?
    var document: Data?
    var attachments: [Attachment]?

    struct Attachment: Codable, Equatable, Sendable {
        let name: String
        let type: String
        let data: Data
    }

    var date: Date { Date(timeIntervalSince1970: start) }
    var display: String {
        guard let number, let unit else { return value }
        let scaled = unit == "%" ? number * 100 : number
        return scaled.formatted(.number.precision(.fractionLength(0...6))) + " " + unit
    }
}

struct HealthDelta: Codable, Sendable {
    var type: String
    var title: String
    var added: [HealthReading]
    var deleted: [String] = []
    var replace = false

    func validate() throws {
        guard !type.isEmpty, type.utf8.count <= 180, !title.isEmpty, title.utf8.count <= 180,
              added.count + deleted.count <= 20000,
              added.allSatisfy({ !$0.id.isEmpty && $0.id.utf8.count <= 256 &&
                  $0.start.isFinite && $0.end.isFinite && abs($0.start) < 6e10 &&
                  $0.end >= $0.start && $0.end < 6e10 && $0.number?.isFinite != false }),
              deleted.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 }) else {
            throw LinkFailure(String(localized: "健康记录格式无效。"))
        }
    }
}

/// Each piece fits one authenticated Link request including base64 and JSON escaping.
struct HealthPiece: Codable, Sendable {
    static let size = 46 * 1024
    static let maximum = 32 * 1024 * 1024
    let generation: UUID
    let batch: UUID
    let offset: Int
    let total: Int
    let bytes: Data

    static func encode(_ change: HealthDelta, generation: UUID) throws -> [Self] {
        try change.validate()
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(change)
        guard data.count <= maximum else { throw LinkFailure(String(localized: "单批健康记录过大，请缩小同步范围。")) }
        let batch = UUID()
        return stride(from: 0, to: data.count, by: size).map { offset in
            Self(generation: generation, batch: batch, offset: offset, total: data.count,
                 bytes: data.subdata(in: offset..<min(offset + size, data.count)))
        }
    }
}
