import Darwin
import Foundation

/// Worker evidence is a lookup hint. Receipts use a separate, restricted subset
/// containing only hashed identities, positions and the evidence type.
struct SourceEvidence: Codable, Equatable, Sendable {
    // Worker labels and receipt hashes must remain stable across language changes.
    static let labels = ["scene": "画面分类", "ocr": "画面文字", "speech": "语音转写", "color": "主色",
                         "subtitle": "字幕", "description": "画面描述", "title": "标题", "note": "备注"]

    var imported: Bool?
    var pin, chat, mid, digest, id, sha, label, text, publication: String?
    var seconds: Double?
    var sent: Int64?
    var offset, length: Int?
    var clock: String?

    /// Offline imports may lack a local file. A link must never redirect a lookup.
    static func safePath(_ relative: String, under root: URL) -> Bool {
        guard !relative.isEmpty, !relative.hasPrefix("/"), !relative.utf8.contains(0),
              !relative.split(separator: "/").contains("..") else { return false }
        let home = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard home >= 0 else { return false }
        defer { close(home) }
        let file = openat(home, relative, O_EVTONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW_ANY)
        guard file >= 0 else { return errno == ENOENT }
        defer { close(file) }
        var info = stat()
        return fstat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    static func safeDatabase(_ url: URL, under root: URL) -> Bool {
        guard url.path.hasPrefix(root.path + "/") else { return false }
        let relative = String(url.path.dropFirst(root.path.count + 1))
        return ["", "-wal", "-shm", "-journal"].allSatisfy { safePath(relative + $0, under: root) }
    }

    static func messageID(imported: Bool, pin: String, chat: String, mid: String) -> String {
        "wc-" + Library.hash((imported ? "import/" : "sync/") + pin + "\(chat.utf8.count):" + chat + mid)
    }

    var item: String? {
        if let imported, let pin, let chat, let mid, id == nil {
            return Self.messageID(imported: imported, pin: pin, chat: chat, mid: mid)
        }
        if imported == nil, let id, !id.isEmpty { return "gm-" + Library.hash(id) }
        return nil
    }

    func isLocator(for item: String) -> Bool {
        func hash(_ string: String?) -> Bool {
            guard let string else { return false }
            return string.utf8.count == 64 && string.allSatisfy { $0.isASCII && $0.isHexDigit }
        }
        guard id == item, hash(String(item.dropFirst(3))), hash(sha), hash(digest),
              text == nil, chat == nil, mid == nil else { return false }
        if imported != nil {
            guard item.hasPrefix("wc-"), hash(pin), let sent, sent > 0,
                  let offset, offset >= 0, let length, length > 0, length <= LinkedItem.excerptLimit else { return false }
            return label == nil && seconds == nil && publication == nil && clock == nil
        }
        guard item.hasPrefix("gm-"), pin == nil, sent == nil, offset == nil, length == nil,
              let label, Self.labels.values.contains(label), let clock,
              clock.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,9})?$"#,
                          options: .regularExpression) != nil else { return false }
        if let seconds, !seconds.isFinite || seconds < 0 { return false }
        if let publication {
            let parts = publication.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 4, parts.allSatisfy({ UInt64($0) != nil }) else { return false }
        }
        return true
    }
}

extension LocalStore {
    /// Called only when assembling one-time review candidates. Never persist the worker's input.
    func sourceCandidate(_ source: SourceEvidence, term: String, item: String) throws -> (LinkedItem, SourceEvidence) {
        guard source.item == item, source.offset == nil, source.length == nil else { throw LinkFailure() }
        let result = try sourceReview(source, term: term, item: item)
        guard result.1.isLocator(for: item) else { throw LinkFailure() }
        return result
    }

    func sourceItem(_ source: SourceEvidence, term: String, item: String) throws -> LinkedItem {
        if source.item == item { return try sourceCandidate(source, term: term, item: item).0 }
        guard source.isLocator(for: item) else { throw LinkFailure() }
        let (current, locator) = try sourceReview(source, term: term, item: item)
        guard locator == source else { throw LinkFailure() }
        return current
    }

    private func sourceReview(_ source: SourceEvidence, term: String, item: String) throws -> (LinkedItem, SourceEvidence) {
        try Task.checkCancellation()
        guard !term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, ContextTags.filter(term) == nil
        else { throw LinkFailure() }
        let id = "source-" + Library.hash(item)
        if let imported = source.imported {
            let (message, quote, offset) = try WeChatSearch.verified(source, term: term, item: item)
            let locator = SourceEvidence(imported: imported, pin: source.pin, digest: source.digest, id: item,
                                         sha: source.sha, sent: message.sent, offset: offset, length: quote.unicodeScalars.count)
            let origin = (imported ? "微信导入" : "微信同步") + " · " + message.sender
            let row = LinkedItem(id: id, kind: "wechat", title: String(message.title.prefix(320)),
                                 text: quote, source: String(origin.prefix(120)), created: Double(message.sent) / 1000)
            return (row, locator)
        }
        let (event, passage) = try verifiedMedia(source, term: term, filter: .init(), item: item)
        guard let match = event.mediaMatch, let label = SourceEvidence.labels[match.kind] else { throw LinkFailure() }
        let locator = SourceEvidence(digest: match.digest, id: item, sha: source.sha, label: label,
                                     publication: match.publication, seconds: match.seconds, clock: event.stamp)
        // Receipts from earlier builds used whole seconds in the wire heading.
        let time = match.seconds.map { String(format: " · %d:%02d", Int($0) / 60, Int($0) % 60) } ?? ""
        let origin = "iPhone · " + event.kind.rawValue + " · " + label + time
        let row = LinkedItem(id: id, kind: event.kind == .video ? "video" : "photo",
                             title: String(event.title.prefix(320)), text: LinkedItem.excerpt(passage, matching: term),
                             source: origin, created: event.date.timeIntervalSince1970)
        return (row, locator)
    }
}
