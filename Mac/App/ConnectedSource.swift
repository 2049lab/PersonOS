import Foundation

enum ConnectedSource: String, Codable, CaseIterable, Sendable, Identifiable {
    case mail = "apple-mail"
    case contacts = "apple-contacts"
    case calendar = "google-calendar"
    case tasks = "google-tasks"
    case people = "google-contacts"
    case gmail
    case drive = "google-drive"
    case github
    var id: String { rawValue }
    var google: Bool { [.calendar, .tasks, .people, .gmail, .drive].contains(self) }
}

struct ConnectedChoice: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let name: String
    let group: String
    let detail: String

    init(id: String, name: String, group: String = "", detail: String = "") {
        self.id = id
        self.name = name
        self.group = group
        self.detail = detail
    }
}

struct ConnectedSelection: Codable, Equatable, Sendable {
    var ids: Set<String> = []
    var options: Set<String> = []
}

struct ConnectedRecord: Identifiable, Sendable {
    let id: String
    let title: String
    let text: String
    let date: Date?
    let url: String

    init(id: String, title: String, text: String, date: Date? = nil, url: String = "") {
        self.id = id
        self.title = title
        self.text = text
        self.date = date
        self.url = url
    }
}

struct ConnectedBatch: Sendable {
    var records: [ConnectedRecord]
    var cursor: String? = nil
    var notice: String? = nil
    var hasMore = false
}

enum ConnectedMode: Equatable, Sendable { case preview, manual, background }

struct ConnectedFailure: LocalizedError, Sendable {
    let message: String
    let settings: URL?
    init(_ message: String, settings: URL? = nil) {
        self.message = message
        self.settings = settings
    }
    var errorDescription: String? { message }
}

protocol ConnectedReader: Sendable {
    func choices() async throws -> [ConnectedChoice]
    func read(_ selection: ConnectedSelection, mode: ConnectedMode, cursor: String?) async throws -> ConnectedBatch
    func disconnect() async throws
}

extension ConnectedReader {
    func disconnect() async throws {}
}
