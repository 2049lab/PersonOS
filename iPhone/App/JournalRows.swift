import Foundation

/// Only Mac scopes go on the wire. A local source filter must never become an "all" request.
enum ItemScope: String, Identifiable {
    case all, phone, mac, apple, hosted, note, web, file, audio, session, library, attachments, media, photo, movie
    case memory, project, manualGoal, manualPerson, cognition, profile, thread, knowledge
    case matter, storyOriginals, goal, person, video, day, mixed, storySession
    static let originals: [Self] = [.note, .web, .session, .photo, .movie, .file, .audio, .library, .attachments]
    static let memories: [Self] = [.memory, .project, .manualGoal, .manualPerson, .cognition, .profile, .thread, .knowledge]
    static let stories: [Self] = [.thread, .matter, .storyOriginals, .goal, .person, .video, .day, .mixed, .storySession]
    var id: String { rawValue }

    var name: String {
        switch self {
        case .all: "全部"
        case .phone: "仅此 iPhone"
        case .mac: "Mac"
        case .apple: "iCloud"
        case .hosted: "PersonOS 云"
        case .note: "手记"
        case .web: "剪藏与链接"
        case .media: "图库"
        case .photo: "图片"
        case .movie: "视频"
        case .file: "文件"
        case .audio: "音频"
        case .attachments: "本机附件"
        case .session: "AI 会话"
        case .library: "连接器资料"
        case .memory: "记忆与主线"
        case .project: "项目"
        case .manualGoal, .goal: "目标"
        case .manualPerson, .person: "人物"
        case .cognition: "认知"
        case .profile: "画像"
        case .thread: "主线"
        case .knowledge: "知识"
        case .matter: "事项"
        case .storyOriginals: "全部原件"
        case .video: "视频"
        case .day: "按天回顾"
        case .mixed: "跨来源主线"
        case .storySession: "AI 会话"
        }
    }

    var macScopes: [Self] {
        switch self {
        case .phone, .apple, .hosted, .attachments: []
        case .all, .mac: [.all, .media, .library]
        default: [self]
        }
    }

    var includesPhone: Bool { [.all, .phone, .note, .attachments, .audio, .file, .web, .photo, .movie].contains(self) }
    var includesApple: Bool { self == .all || self == .apple || self == .note || self == .web }
    var includesCloud: Bool { [.all, .hosted, .memory, .note, .web, .file, .audio, .session, .photo, .movie].contains(self) }

    func includes(note: HandNote) -> Bool {
        switch self {
        case .web: JournalLink.containsLink(note.text)
        case .photo: note.attachment?.kind == .image
        case .movie: note.attachment?.kind == .video
        case .attachments: note.attachment != nil
        case .audio: note.attachment?.kind == .audio
        case .file: note.attachment?.kind == .file
        default: includesPhone
        }
    }

    func includes(record: CloudRecord) -> Bool {
        switch self {
        case .all, .hosted: true
        case .web: ["web", "article", "bookmark"].contains(record.category)
                || (record.level < 2 && (JournalLink(record.capture?.canonicalURL) != nil
                    || JournalLink.containsLink(record.body)))
        case .photo: ["image", "photo"].contains(record.category)
        case .movie: record.category == "video"
        case .file: ["file", "document"].contains(record.category)
        case .audio: ["audio", "recording"].contains(record.category)
        case .note: ["note", "journal"].contains(record.category)
        case .session: ["session", "conversation", "chat"].contains(record.category)
        case .memory: record.category == "memory"
        default: false
        }
    }
}

enum JournalID: Hashable {
    case phone(UUID), mac(String), apple(UUID), cloud(String)
    var key: String {
        switch self {
        case .phone(let id): "phone:" + id.uuidString
        case .mac(let id): "mac:" + id
        case .apple(let id): "apple:" + id.uuidString
        case .cloud(let id): "cloud:" + id
        }
    }
}

enum CloudTimestamp {
    static func parse(_ value: String) -> Date? {
        (try? Date(value, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
            ?? (try? Date(value, strategy: .iso8601))
    }
}

struct JournalRow: Identifiable {
    let id: JournalID
    let item: LinkedItem
    var local: HandNote?
    var onMac = false
    var level: Int?
    var conversation: JournalConversation?
    var date: Date { Date(timeIntervalSince1970: item.created) }

    var categoryLabel: String? {
        guard case .mac = id, item.kind == "memory",
              let name = item.source.split(separator: "·").first?.trimmingCharacters(in: .whitespaces) else { return nil }
        return ItemScope.memories.dropFirst().first(where: { $0.name == name })?.name
    }

    private static func cloudBody(_ row: CloudRecord) -> String {
        guard row.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return row.body }
        return row.fields.prefix(3).map { $0.label + "  " + $0.value }.joined(separator: "\n")
    }

    /// Merge paired notes by stable ID even while a Mac page still holds an older edit.
    /// Legacy one-off exports require the same revision and text.
    static func rows(notes: [HandNote], results: [LinkedItem], filter: ItemScope, query: String,
                     apple: [AppleNote] = [], cloud: [CloudRecord] = []) -> [Self] {
        var byID: [JournalID: Self] = [:]
        if !filter.macScopes.isEmpty {
            for item in results {
                let id = JournalID.mac(item.id)
                byID[id] = Self(id: id, item: item, onMac: true, conversation: JournalConversation(item, query: query))
            }
        }
        let tag = ContextTags.filter(query)
        func matches(_ title: String, _ text: String, _ source: String) -> Bool {
            if query.isEmpty { return true }
            if let tag { return ContextTags.matches(tag, in: title + "\n" + text) }
            return title.localizedStandardContains(query) || text.localizedStandardContains(query)
                || source.localizedStandardContains(query)
        }
        if filter.includesPhone {
            for note in notes where filter.includes(note: note) && matches("", note.text, note.attachment?.name ?? "") {
                let macID = JournalID.mac(note.binding?.remoteID ?? ("iphone-" + note.exportID.uuidString))
                let uploaded = note.binding.map { !$0.dirty } ?? (byID[macID]?.item.text == note.text)
                if uploaded || note.binding != nil { byID.removeValue(forKey: macID) }
                let id = JournalID.phone(note.id)
                byID[id] = Self(id: id, item: note.item, local: note, onMac: uploaded)
            }
        }
        if filter.includesApple {
            for note in apple where matches(note.title, note.text, note.source) {
                if filter == .web && !JournalLink.containsLink(note.text) { continue }
                let id = JournalID.apple(note.id)
                let item = LinkedItem(id: note.id.uuidString, kind: "note", title: note.title, text: note.text,
                                      source: note.source, created: note.created.timeIntervalSince1970)
                byID[id] = Self(id: id, item: item)
            }
        }
        if filter.includesCloud {
            for row in cloud where filter.includes(record: row) {
                let address = row.level < 2 ? JournalLink(row.capture?.canonicalURL)?.url.absoluteString : nil
                guard matches(row.title, row.body, row.source) || (tag == nil && address?.localizedStandardContains(query) == true)
                    || (tag == nil && row.fields.contains {
                    $0.label.localizedStandardContains(query) || $0.value.localizedStandardContains(query)
                }) else { continue }
                let id = JournalID.cloud(row.id)
                let date = CloudTimestamp.parse(row.createdAt)
                let item = LinkedItem(id: row.id, kind: row.category, title: row.title.isEmpty ? "未命名资料" : row.title,
                                      text: row.level < 2 ? Self.cloudBody(row) : "", source: row.source,
                                      created: (date ?? .distantPast).timeIntervalSince1970, originalURL: address)
                byID[id] = Self(id: id, item: item, level: row.level)
            }
        }
        return byID.values.sorted { left, right in
            left.date == right.date ? left.id.key < right.id.key : left.date > right.date
        }
    }
}

/// Item offsets belong to each remote index, regardless of merged or deduplicated rows.
struct MacJournalPage: Equatable {
    static let limit = 40
    private(set) var items: [LinkedItem] = []
    private(set) var more = false

    mutating func receive(_ batch: [LinkedItem], appending: Bool) {
        if !appending { items.removeAll(keepingCapacity: true) }
        items.append(contentsOf: batch)
        more = batch.count == Self.limit
    }
}
