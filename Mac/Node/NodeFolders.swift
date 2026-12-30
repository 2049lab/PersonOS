import Darwin
import Foundation

/// A manifest is scoped to the pairing and folder approval. It contains hashes
/// and file stamps only. The approved source remains the queue while offline.
enum NodeFolders {
    struct Stats: Codable, Equatable, Sendable {
        var eligible = 0, staged = 0, skipped = 0, rejected = 0, pending = 0, delivered = 0
    }

    struct Result: Sendable {
        var folders = [UUID: Stats]()
        var connected: Bool?
        var permissions: SyncHostPermissions?
        var incompatible = false
        private func sum(_ field: KeyPath<Stats, Int>) -> Int {
            folders.values.reduce(0) { $0 + $1[keyPath: field] }
        }
        var eligible: Int { sum(\.eligible) }
        var staged: Int { sum(\.staged) }
        var skipped: Int { sum(\.skipped) }
        var rejected: Int { sum(\.rejected) }
        var pending: Int { sum(\.pending) }
        var delivered: Int { sum(\.delivered) }
    }

    /// Basename globs apply at any depth. A slash anchors a glob at the
    /// selected directory, and a complete ** segment matches zero or more levels.
    private struct Filter: Sendable {
        let parts: [String]

        init(_ pattern: String) throws {
            guard NodeSettings.printable(pattern, limit: 256), !pattern.hasPrefix("/"),
                  !pattern.contains("\\"), !pattern.contains("//") else {
                throw LinkFailure("Use relative exclude patterns.")
            }
            parts = pattern.lowercased().precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init)
            guard !parts.isEmpty, !parts.contains(".."), !parts.contains(".") else {
                throw LinkFailure("Use folder names or relative exclude patterns.")
            }
        }

        func matches(_ path: [String]) -> Bool {
            if parts.count == 1 { return fnmatch(parts[0], path.last ?? "", FNM_NOESCAPE) == 0 }
            var positions: Set<Int> = [0]
            for part in parts {
                guard let first = positions.min() else { return false }
                if part == "**" { positions = Set(first...path.count) }
                else {
                    positions = Set(positions.compactMap { index in
                        index < path.count && fnmatch(part, path[index], FNM_NOESCAPE) == 0 ? index + 1 : nil
                    })
                }
            }
            return positions.contains(path.count)
        }
    }

    private struct Selection {
        let scope: FolderFiles
        let root: URL
        let directory: String
        let approval: String
        let excluding: FolderFiles.Exclusion

        init(_ path: String, _ patterns: [String]) throws {
            guard NodeSettings.printable(path, limit: 1024), path.hasPrefix("/") || path.hasPrefix("~/"),
                  !path.split(separator: "/").contains(".."), patterns.count <= 64
            else { throw LinkFailure("Check the folder path and relative exclude patterns.") }
            let filters = try patterns.map(Filter.init)

            let home = FolderFiles.diskURL(Library.agentHome)
            let expanded = path.hasPrefix("~/") ? home.path + "/" + path.dropFirst(2) : path
            let url = FolderFiles.diskURL(URL(fileURLWithPath: expanded, isDirectory: true))
            root = FolderFiles.diskURL(url.standardizedFileURL)
            guard root.path == FolderFiles.diskURL(url.resolvingSymlinksInPath()).path else { throw FolderFiles.Failure.scope }
            let support = FolderFiles.diskURL(Library.support.resolvingSymlinksInPath())
            if ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil {
                guard home.path == support.appendingPathComponent("fixture").path,
                      root.path.hasPrefix(home.path + "/") else { throw FolderFiles.Failure.scope }
                scope = FolderFiles(home: home, stores: [])
            } else {
                scope = FolderFiles(home: home, stores: [support, Library.media, Library.kristal])
            }
            directory = try scope.validate(root).identity
            // An edited path, removed exclusion, or replacement at the same
            // location requires new consent before the next background scan.
            approval = FolderFiles.hash(([directory, root.path] + patterns).joined(separator: "\u{0}"))
            excluding = { relative in
                let name = String(relative.split(separator: "/").last ?? "")
                guard !name.hasPrefix("."), !name.contains(":"), !name.contains("\\"),
                      NodeSettings.printable(name, limit: 255) else { return true }
                guard !filters.isEmpty else { return false }
                let parts = relative.lowercased().precomposedStringWithCanonicalMapping.split(separator: "/").map(String.init)
                return filters.contains { $0.matches(parts) }
            }
        }
    }

    static func validate(_ path: String, excluding: [String]) throws -> String {
        try Selection(path, excluding).root.path
    }

    static func identity(_ path: String, excluding: [String] = []) throws -> String {
        try Selection(path, excluding).approval
    }

    static func preview(_ path: String, excluding: [String]) throws -> (files: Int, bytes: Int64) {
        let selection = try Selection(path, excluding)
        return try selection.scope.preview(selection.root, excluding: selection.excluding)
    }

    static func sync(_ folders: [NodeSettings.Folder], peer: PersonalHostPeer) async throws -> Result {
        guard peer.rights == [.collect], folders.count <= 32, Set(folders.map(\.id)).count == folders.count
        else { throw LinkFailure("Check folder approvals and pairing permissions.") }
        let manifest = try Manifest(peer: peer)
        let sender = Sender(peer: peer)
        var result = Result()
        for folder in folders where folder.enabled {
            try Task.checkCancellation()
            let key = folder.id.uuidString
            var stats = Stats()
            do {
                guard let approval = peer.folderApprovals?[key] else { throw FolderFiles.Failure.scope }
                let selection = try Selection(folder.path, folder.exclude)
                guard selection.approval == approval else { throw FolderFiles.Failure.moved }
                let records = try await manifest.read(key)
                stats.delivered = records.count
                let scan = try await selection.scope.reconcile(
                    selection.root, id: selection.directory, records: records,
                    excluding: selection.excluding,
                    admit: { await sender.canSend($0) },
                    checkpoint: { try await manifest.confirm($0, folder: key) },
                    save: { try await sender.send($0, id: $1, name: $2, digest: $3) },
                    progress: { _, _, _ in })
                try await manifest.markMissing(scan.records.values.filter { $0.missing && records[$0.identity]?.missing != true },
                                               folder: key)
                stats.eligible = scan.eligible
                stats.staged = scan.saved
                stats.skipped = scan.skipped
                stats.pending = scan.deferred + (await sender.takeFailures())
                stats.rejected = scan.failed
                stats.delivered = scan.records.count
            } catch is CancellationError { throw CancellationError() }
            catch {
                stats.pending = await sender.takeFailures()
                stats.rejected += 1
            }
            result.folders[folder.id] = stats
        }
        result.connected = await sender.connected
        result.permissions = await sender.permissions
        result.incompatible = await sender.incompatible
        return result
    }

    private actor Manifest {
        let db: SQL

        init(peer: PersonalHostPeer) throws {
            let root = Library.support.appendingPathComponent("Node")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            db = try SQL(root.appendingPathComponent(peer.id.uuidString + ".folders.sqlite3"))
            try db.run("PRAGMA synchronous=FULL")
            try db.run("""
                CREATE TABLE IF NOT EXISTS entries(
                  folder TEXT, item TEXT, path TEXT, identity TEXT, stamp TEXT, digest TEXT, missing INTEGER,
                  PRIMARY KEY(folder, item))
                """)
        }

        func read(_ folder: String) throws -> [String: FolderFiles.Record] {
            var records = [String: FolderFiles.Record]()
            for row in try db.run("SELECT * FROM entries WHERE folder=?", [folder]) {
                let record = FolderFiles.Record(id: row["item"], key: row["path"], identity: row["identity"],
                                                stamp: row["stamp"], digest: row["digest"], missing: row["missing"] == "1")
                records[record.identity] = record
            }
            return records
        }

        func confirm(_ record: FolderFiles.Record, folder: String) throws {
            try db.run("INSERT OR REPLACE INTO entries VALUES(?,?,?,?,?,?,0)",
                       [folder, record.id, record.key, record.identity, record.stamp, record.digest])
        }

        func markMissing(_ records: [FolderFiles.Record], folder: String) throws {
            guard !records.isEmpty else { return }
            try db.write {
                for record in records {
                    try db.run("UPDATE entries SET missing=1 WHERE folder=? AND item=?", [folder, record.id])
                }
            }
        }
    }

    private actor Sender {
        let peer: PersonalHostPeer
        var connected: Bool?
        var permissions: SyncHostPermissions?
        var incompatible = false
        private var bytes: Int64 = 128 * 1024 * 1024
        private var files = 256
        private var failures = 0

        init(peer: PersonalHostPeer) { self.peer = peer }

        func canSend(_ size: Int64) -> Bool { connected != false && files > 0 && bytes >= size }

        func takeFailures() -> Int {
            defer { failures = 0 }
            return failures
        }

        func send(_ url: URL, id: String, name: String, digest: String) async throws -> Bool {
            let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
            guard fd >= 0 else { throw FolderFiles.Failure.changed }
            let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? input.close() }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  (1...FolderFiles.maxBytes).contains(info.st_size), canSend(info.st_size),
                  FolderFiles.acceptsFilename(name) else { throw FolderFiles.Failure.changed }
            let size = Int(info.st_size)
            let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
            let file = PersonalHostFolderPacket.File(id: id, name: name, digest: digest, size: size, modified: max(0, modified))
            do {
                if connected == nil {
                    let status = try await peer.call(.status)
                    permissions = SyncHostPermissions(status)
                    connected = status.acceptsFiles == true
                    guard connected == true else { throw LinkFailure() }
                }
                files -= 1
                bytes -= Int64(size)
                var offset = 0
                while offset < size {
                    try Task.checkCancellation()
                    try input.seek(toOffset: UInt64(offset))
                    let count = min(PersonalHostFolderPacket.chunk, size - offset)
                    guard let block = try input.read(upToCount: count), block.count == count else { throw LinkFailure() }
                    let packet = PersonalHostFolderPacket(file: file, offset: offset, data: block)
                    guard let ack = try await peer.call(.folder(packet)).fileReceipt,
                          ack.id == id, ack.digest == digest, ack.next >= offset + count, ack.next <= size,
                          ack.committed == (ack.next == size), ack.committed || ack.next.isMultiple(of: PersonalHostFolderPacket.chunk)
                    else { throw LinkFailure() }
                    offset = ack.next
                }
                return true
            } catch is CancellationError { throw CancellationError() }
            catch {
                failures += 1
                if (error as? LinkFailure)?.reason == PersonalHostWire.incompatible { incompatible = true }
                // A rejected or removed file shouldn't starve the rest of a
                // working connection. Stop the pass promptly if the inbox is down.
                if connected == true { connected = (try? await peer.call(.status).acceptsFiles) == true }
                else { connected = false }
                throw error
            }
        }
    }
}
