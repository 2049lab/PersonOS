import Darwin
import Foundation

/// The worker proposes a checkpoint. Only the host can commit it to the active grant.
struct HubMailProgress {
    static let limit = 160 * 1024
    let data: Data
    let owner: String
    let more: Bool

    static func supported(_ slug: String, files: [String: String]) -> Bool {
        ["gmail", "microsoft-365", "zoho-office"].contains(slug) && files["shared/mail/mail_cursor.py"] != nil
    }

    init(_ data: Data) throws {
        guard data.count <= Self.limit,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object.count == 4, let version = object["version"] as? NSNumber,
              CFGetTypeID(version) == CFNumberGetTypeID(), version.stringValue == "1",
              let owner = object["owner"] as? String, !owner.isEmpty, owner.unicodeScalars.count <= 256,
              object["state"] is [String: Any], let more = object["more"] as? NSNumber,
              CFGetTypeID(more) == CFBooleanGetTypeID() else {
            throw LocalFailure(String(localized: "邮件同步进度格式无效，请更新插件。"))
        }
        self.data = data
        self.owner = owner
        self.more = more.boolValue
    }

    func restore(in directory: URL) throws {
        try data.write(to: directory.appendingPathComponent(".mail-state.json"), options: .withoutOverwriting)
    }

    static func proposed(in directory: URL, previous: Self?) throws -> Self {
        let path = directory.appendingPathComponent(".mail-next.json")
        let invalid = LocalFailure(String(localized: "未收到有效的邮件同步进度，稍后重试。"))
        let fd = open(path.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw invalid }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
              info.st_size <= limit,
              let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit + 1),
              data.count == info.st_size else { throw invalid }
        let next = try Self(data)
        if let previous, next.owner != previous.owner {
            throw LocalFailure(String(localized: "邮箱账号已变化，请重新连接。"))
        }
        return next
    }
}
