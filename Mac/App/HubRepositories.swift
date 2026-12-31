import AppKit
import Darwin
import SwiftUI

/// Pin the folders the user selected. A replacement checkout at the same path
/// must be explicitly authorized before a collector can read it.
enum HubRepositories {
    static let limit = 12

    static func validAuthors(_ value: String, multiple: Bool) -> Bool {
        let addresses = value.components(separatedBy: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ")) }
        guard addresses.count <= (multiple ? 5 : 1),
              Set(addresses.map { $0.lowercased() }).count == addresses.count else { return false }
        return addresses.allSatisfy { address in
            let parts = address.split(separator: "@", omittingEmptySubsequences: false)
            return address.utf8.count <= 254 && parts.count == 2 && parts.allSatisfy { !$0.isEmpty }
                && address.utf8.allSatisfy { (33...126).contains($0) && !"<>;".utf8.contains($0) }
        }
    }

    /// Only inspect literal user.email values. Git can load other files and run helpers.
    private static func author(in url: URL) throws -> String? {
        let fd = open(FolderFiles.diskURL(url).path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let limit = 64 * 1024
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size <= limit else { throw CocoaError(.fileReadCorruptFile) }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size, !data.contains(0), let config = String(data: data, encoding: .utf8)
        else { throw CocoaError(.fileReadCorruptFile) }

        var inUser = false
        var email: String?
        for raw in config.split(whereSeparator: \.isNewline) {
            let line = raw.prefix { $0 != "#" && $0 != ";" }.trimmingCharacters(in: .whitespaces)
            guard !line.hasSuffix("\\") else { throw CocoaError(.fileReadCorruptFile) }
            if line.hasPrefix("[") {
                inUser = line.lowercased() == "[user]"
                continue
            }
            guard inUser, let split = line.firstIndex(of: "="),
                  line[..<split].trimmingCharacters(in: .whitespaces).lowercased() == "email" else { continue }
            var value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\"") && value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            guard !value.contains("\""), !value.contains("\\"), validAuthors(value, multiple: false)
            else { throw CocoaError(.fileReadCorruptFile) }
            email = value
        }
        return email
    }

    @concurrent static func suggestedAuthors(_ folders: [URL], home: URL, multiple: Bool) async -> String? {
        let paths = folders.map(\.path)
        guard let grant = try? fingerprint(paths) else { return nil }
        lazy var global = try? author(in: home.appendingPathComponent(".gitconfig"))
        var seen = Set<String>(), addresses = [String]()
        for folder in folders {
            guard !Task.isCancelled else { return nil }
            do {
                guard let email = try author(in: folder.appendingPathComponent(".git/config")) ?? global else { return nil }
                if seen.insert(email.lowercased()).inserted { addresses.append(email) }
            } catch { return nil }
        }
        let value = addresses.joined(separator: ", ")
        guard validAuthors(value, multiple: multiple), (try? fingerprint(paths)) == grant else { return nil }
        return value
    }

    static func fingerprint(_ paths: [String]) throws -> String {
        let denied = LocalFailure(String(localized: "请选择普通本地 Git 仓库的根目录，避开链接、工作树和受保护的目录。"))
        guard (1...limit).contains(paths.count), Set(paths).count == paths.count else { throw denied }
        var identities = [String]()
        for path in paths {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let git = url.appendingPathComponent(".git", isDirectory: true)
            guard path.hasPrefix("/"), path == url.standardizedFileURL.path,
                  ImportChoice.files.allowsSelection(url) else { throw denied }
            for directory in [url, git] {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: directory.path),
                      attrs[.type] as? FileAttributeType == .typeDirectory,
                      let disk = attrs[.systemNumber] as? NSNumber,
                      let inode = attrs[.systemFileNumber] as? NSNumber else { throw denied }
                identities.append("\(disk):\(inode)")
            }
        }
        return Library.hash(identities.joined(separator: "/"))
    }

    static func verify(_ request: inout [String: String]) throws {
        guard let expected = request.removeValue(forKey: "repositoryGrant"),
              let value = request["repositories"],
              let paths = try? JSONDecoder().decode([String].self, from: Data(value.utf8)),
              try fingerprint(paths) == expected else {
            throw LocalFailure(String(localized: "已选仓库有变化，请重新连接。"))
        }
    }
}

struct RepositoryPicker: View {
    @Binding var folders: [URL]
    @Binding var issue: String
    @Binding var email: String
    let multiple: Bool
    var suggestAuthors = false
    @State private var edited = false
    @State private var suggestion = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SnapshotField(label: multiple ? String(localized: "本人 Git 提交邮箱，多个用英文逗号分隔（最多 5 个）")
                                          : String(localized: "本人 Git 提交邮箱"),
                          text: Binding(get: { email }, set: { edited = true; email = $0 }))
            if !email.isEmpty && !HubRepositories.validAuthors(email, multiple: multiple) {
                Text(String(localized: "请核对邮箱格式并移除重复项。")).foregroundStyle(POS.posTextDanger)
            }
            HStack {
                Text(String(localized: "本地仓库")).fontWeight(.medium)
                Spacer()
                Button(String(localized: "选择仓库…"), action: choose).buttonStyle(POSChoice())
                    .disabled(folders.count >= HubRepositories.limit)
            }
            if !folders.isEmpty {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(folders, id: \.path) { folder in
                            HStack(spacing: 8) {
                                Image(systemName: "folder").foregroundStyle(Color.hint)
                                Text(folder.path).lineLimit(1).truncationMode(.middle).help(folder.path)
                                Spacer()
                                Button { folders.removeAll { $0 == folder }; issue = "" } label: {
                                    Image(systemName: "xmark").frame(width: 24, height: 24)
                                }.buttonStyle(.plain).accessibilityLabel(String(localized: "移除 \(folder.lastPathComponent)"))
                            }.frame(height: 28)
                        }
                    }
                }.frame(height: CGFloat(min(folders.count, 4) * 32))
            }
            Text(String(localized: "邮箱和目录保存在本机钥匙串。提交标题可能包含敏感信息，请只选择允许留存的仓库。"))
                .foregroundStyle(Color.hint).fixedSize(horizontal: false, vertical: true)
        }
        .task(id: folders) {
            guard suggestAuthors, !edited, email == suggestion else { return }
            email = ""
            suggestion = ""
            let selected = folders
            guard !selected.isEmpty else { return }
            let value = await HubRepositories.suggestedAuthors(selected, home: FileManager.default.homeDirectoryForCurrentUser,
                                                              multiple: multiple)
            guard let value, !Task.isCancelled, !edited, folders == selected, email.isEmpty else { return }
            suggestion = value
            email = value
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "选择本地 Git 仓库")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        guard panel.runModal() == .OK else { return }
        let selected = folders + panel.urls.filter { !folders.contains($0) }
        guard selected.count <= HubRepositories.limit else { issue = String(localized: "最多可选 12 个仓库。"); return }
        do {
            _ = try HubRepositories.fingerprint(selected.map(\.path))
            folders = selected
            issue = ""
        } catch {
            issue = (error as? LocalFailure)?.message ?? String(localized: "无法验证仓库。")
        }
    }
}
