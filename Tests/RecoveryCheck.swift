import CryptoKit
import Darwin
import Foundation
import SQLite3

private final class RecoveryVault: PAConfigurationStore {
    var data: Data?
    var writes = 0
    func read() -> Data? { data }
    func replace(_ data: Data) { writes += 1; self.data = data }
    func remove() { fatalError("Unexpected vault reset") }
}

@main enum RecoveryCheck {
    static let fm = FileManager.default
    static let root = Library.support
    static let snapshot = root.appendingPathComponent("Recovery/PersonOS.sqlite3/before-v1/original.sqlite3")
    static let store = StoreUpgrade.registry

    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Recovery assertion at line \(line)") }
    }

    static func mustFail(_ body: () throws -> Void, line: Int = #line) throws {
        do { try body() } catch { return }
        throw LocalFailure("Unexpected success at line \(line)")
    }

    @MainActor static func main() async {
        do {
            let executable = Bundle.main.executableURL!
            let parent = executable.deletingLastPathComponent()
            let scenario = CommandLine.arguments[1]
            let name = scenario == "interrupt" ? "restore" : scenario
            try check(parent.lastPathComponent.hasPrefix("recovery.") &&
                      parent.deletingLastPathComponent().lastPathComponent == ".build" &&
                      root.path == parent.appendingPathComponent(name).path)
            try Library.prepare()
            switch scenario {
            case "registry": try registry()
            case "restore": try restore(executable)
            case "interrupt":
                _ = try store.open { db in
                    try db.run("INSERT INTO policy VALUES('interrupted','yes')")
                    _exit(17)
                }
                throw LocalFailure("Interruption fixture did not run")
            case "newer": try newer()
            case "damage": try damage()
            case "queue": try await queue()
            case "pairing": try pairing()
            default: throw LocalFailure("Unknown scenario")
            }
            print("PASS  recovery · \(scenario)")
        } catch {
            FileHandle.standardError.write(Data("FAIL  \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func seed() throws -> SQL {
        let db = try SQL(Library.database)
        try db.run("PRAGMA journal_mode=WAL")
        try db.run("PRAGMA wal_autocheckpoint=0")
        try db.run("CREATE TABLE policy(key TEXT PRIMARY KEY,value TEXT NOT NULL)")
        try db.run("INSERT INTO policy VALUES('browser','off')")
        try db.run("CREATE TABLE paired_journals(seq INTEGER PRIMARY KEY AUTOINCREMENT,item TEXT UNIQUE NOT NULL,removed INTEGER NOT NULL)")
        try db.run("INSERT INTO paired_journals VALUES(7,'journal',1)")
        try db.run("CREATE TABLE access_history(id TEXT PRIMARY KEY,stamp REAL NOT NULL,receipt TEXT NOT NULL)")
        try db.run("INSERT INTO access_history VALUES('receipt',2,'synthetic')")
        return db
    }

    static func verify(_ db: SQL) throws {
        try check(try db.run("SELECT value FROM policy WHERE key='browser'").first?["value"] == "off")
        try check(try db.run("SELECT seq FROM paired_journals WHERE removed=1").first?["seq"] == "7")
        try check(try db.run("SELECT id FROM access_history").first?["id"] == "receipt")
    }

    static func registry() throws {
        let legacy = try seed()
        try check(try !store.isReady())
        do {
            _ = try store.open(availableBytes: 1) { _ in fatalError("Insufficient space") }
            throw LocalFailure("Expected low space")
        } catch StoreUpgrade.Failure.space {}
        try check(!fm.fileExists(atPath: snapshot.path))
        try legacy.run("BEGIN IMMEDIATE")
        do {
            _ = try Archive.openRegistry()
            throw LocalFailure("Competing writer was ignored")
        } catch let failure as LocalFailure where failure.databaseBusy {}
        try legacy.run("ROLLBACK")
        try check(!fm.fileExists(atPath: snapshot.path))
        try legacy.run("CREATE TABLE captures(id,channel,kind,url,title,body,source,attachment,created,updated)")
        try legacy.run("INSERT INTO captures VALUES('old','manual','journal','','T','body','Notes','test.txt',1,2)")
        try mustFail { _ = try Archive.openRegistry() }
        try check(try legacy.run("PRAGMA user_version").first?["user_version"] == "0")
        try check(try legacy.run("SELECT name FROM sqlite_master WHERE name='audit'").isEmpty)
        try check(try legacy.run("SELECT 1 FROM policy WHERE key='archive-v1'").isEmpty)
        try verify(SQL(snapshot, readOnly: true, immutable: true))
        for (url, mode) in [(snapshot, 0o600), (snapshot.deletingLastPathComponent(), 0o700)] {
            try check(try fm.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int == mode)
        }
        try fm.createDirectory(at: Library.attachments, withIntermediateDirectories: true)
        try Data("demo".utf8).write(to: Library.attachments.appendingPathComponent("test.txt"))
        let db = try Archive.openRegistry()
        try verify(db)
        try check(try store.isReady())
        try check(try db.run("PRAGMA user_version").first?["user_version"] == "1")
        try check(try db.run("SELECT * FROM captures").count == 1)
        try db.run("INSERT INTO audit VALUES(1,'test','open','')")
        try db.run("BEGIN IMMEDIATE")
        try db.run("UPDATE policy SET value='on' WHERE key='browser'")
        try verify(Archive.openRegistry())
        try db.run("ROLLBACK")
        try mustFail { try store.restoreMissing() }
        try check(try db.run("SELECT * FROM audit").count == 1)
        var oldWriter: OpaquePointer?
        try check(sqlite3_open(Library.database.path, &oldWriter) == SQLITE_OK)
        defer { sqlite3_close(oldWriter) }
        try check(sqlite3_exec(oldWriter, "DELETE FROM policy", nil, nil, nil) == SQLITE_ERROR)
        try verify(db)
        try legacy.run("PRAGMA user_version=2")
        try mustFail { _ = try db.run("DELETE FROM policy") }
        try mustFail { try db.write { fatalError("Stale writer entered SDK block") } }
        try verify(legacy)
    }

    static func restore(_ executable: URL) throws {
        _ = try seed()
        let child = Process()
        child.executableURL = executable
        child.arguments = ["interrupt"]
        try child.run()
        child.waitUntilExit()
        try check(child.terminationStatus == 17)
        try check(try SQL(Library.database).run("SELECT 1 FROM policy WHERE key='interrupted'").isEmpty)
        try mustFail { try store.restoreMissing() }
        try fm.moveItem(at: Library.database, to: root.appendingPathComponent("kept"))
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: Library.database.path + suffix)
            if fm.fileExists(atPath: sidecar.path) {
                try mustFail { try store.restoreMissing() }
                try fm.moveItem(at: sidecar, to: root.appendingPathComponent("kept" + suffix))
            }
        }
        let wal = URL(fileURLWithPath: Library.database.path + "-wal")
        try Data("unclaimed".utf8).write(to: wal, options: .withoutOverwriting)
        try mustFail { try store.restoreMissing() }
        try fm.removeItem(at: wal)
        try mustFail { _ = try Archive.openRegistry() }
        try check(!fm.fileExists(atPath: Library.database.path))
        let original = try Data(contentsOf: snapshot)
        try Data("damaged".utf8).write(to: snapshot)
        try mustFail { try store.restoreMissing() }
        try check(!fm.fileExists(atPath: Library.database.path))
        try original.write(to: snapshot)
        try store.restoreMissing()
        try verify(Archive.openRegistry())
        try fm.moveItem(at: Library.database, to: root.appendingPathComponent("after"))
        try mustFail { try store.restoreMissing() }
        try mustFail { _ = try Archive.openRegistry() }
    }

    static func newer() throws {
        let db = try seed()
        try db.run("PRAGMA user_version=999")
        try mustFail { _ = try store.isReady() }
        try mustFail { _ = try AccessHistory.recent() }
        do {
            _ = try Archive(browserOnly: true)
            throw LocalFailure("Unexpected browser write")
        } catch StoreUpgrade.Failure.newer {}
        try check(try db.run("PRAGMA user_version").first?["user_version"] == "999")
        try check(try db.run("SELECT name FROM sqlite_master WHERE name='audit'").isEmpty)
        try check(!fm.fileExists(atPath: root.appendingPathComponent("Recovery").path))
        try verify(db)
    }

    static func damage() throws {
        let other = root.appendingPathComponent("other")
        try Data("untouched".utf8).write(to: other)
        try fm.createSymbolicLink(at: Library.database, withDestinationURL: other)
        try mustFail { _ = try Archive.openRegistry() }
        try fm.removeItem(at: Library.database)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Recovery"), withDestinationURL: other)
        try mustFail { _ = try Archive.openRegistry() }
        try fm.removeItem(at: root.appendingPathComponent("Recovery"))
        try check(try String(contentsOf: other, encoding: .utf8) == "untouched")
        let db = try SQL(Library.database)
        try db.run("CREATE TABLE policy(key TEXT,other TEXT)")
        try mustFail { _ = try Archive.openRegistry() }
        try check(try db.run("PRAGMA user_version").first?["user_version"] == "0")
        try check(try db.run("SELECT 1 FROM sqlite_master WHERE name='audit'").isEmpty)
        try db.run("DROP TABLE policy")
        try db.run("CREATE TABLE policy(key TEXT, value TEXT)")
        try mustFail { _ = try Archive.openRegistry() }
    }

    static func peer() -> PersonalHostPeer {
        PersonalHostPeer(id: UUID(), name: "Fixture", port: 4040, key: Data(repeating: 7, count: 32),
                         rights: [.collect], sources: [.codex])
    }

    static func queue() async throws {
        let peer = peer()
        let file = root.appendingPathComponent(peer.id.uuidString + ".sqlite3")
        let db = try SQL(file)
        try db.run("CREATE TABLE checkpoint(agent TEXT,path TEXT,stamp TEXT,PRIMARY KEY(agent,path))")
        try db.run("INSERT INTO checkpoint VALUES('codex','token','stamp')")
        try db.run("CREATE TABLE pending(seq INTEGER PRIMARY KEY AUTOINCREMENT,agent TEXT,id TEXT UNIQUE,payload TEXT)")
        let id = "session-" + Library.hash("sample")
        let packet = PersonalHostTranscript(id: id, agent: .codex, title: "Example",
                                            turns: [.init(role: "user", text: "synthetic phrase", at: 100)])
        let cipher = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: peer.key),
                                            info: Data("PersonOS Studio Outbox v1".utf8), outputByteCount: 32)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(packet), using: cipher, authenticating: Data(id.utf8))
        let payload = sealed.combined!.base64EncodedString()
        try db.run("INSERT INTO pending VALUES(8,?,?,?)", [LocalAgent.codex.id, id, payload])
        let outbox = try PersonalHostOutbox(folder: root, peer: peer)
        try check(try await outbox.count() == 1)
        let item = try await outbox.next(sources: [.codex])
        try check(item?.seq == "8" && item?.packet.turns.first?.text == "synthetic phrase")
        try check(try db.run("SELECT stamp FROM checkpoint").first?["stamp"] == "stamp")
        try check(try db.run("SELECT payload FROM pending").first?["payload"] == payload)
        try db.run("PRAGMA user_version=2")
        guard let item else { throw LocalFailure("Missing staged packet") }
        do {
            try await outbox.confirm(item, receipt: .init(id: "sample", changed: true))
            throw LocalFailure("Stale queue consumed a pending packet")
        } catch StoreUpgrade.Failure.newer {}
        try mustFail { _ = try PersonalHostOutbox(folder: root, peer: peer) }
        try check(try db.run("SELECT payload FROM pending").first?["payload"] == payload)
    }

    @MainActor static func pairing() throws {
        let vault = RecoveryVault()
        let known = peer()
        let config = PersonalHostConfiguration(formatVersion: nil, peers: [known], consumed: [UUID(): .now])
        let original = try JSONEncoder().encode(config)
        vault.data = original
        let gateway = PersonalHostGateway(vault: vault, name: "Synthetic")
        gateway.resume()
        defer { gateway.lock(stopping: true) }
        try check(gateway.current && gateway.config.owner == config.owner && gateway.config.peers.first?.key == known.key)
        try check(gateway.config.peers.first?.acceptsFiles == nil && vault.writes == 0)
        var future = try JSONSerialization.jsonObject(with: original) as! [String: Any]
        future["formatVersion"] = 9
        let unsupported = try JSONSerialization.data(withJSONObject: future)
        vault.data = unsupported
        try mustFail { try gateway.revoke(known.id) }
        let next = PersonalHostGateway(vault: vault, name: "Synthetic")
        next.resume()
        defer { next.lock(stopping: true) }
        try check(!next.current && !next.issue.isEmpty)
        try mustFail { try next.host(enabled: false, background: false, phone: false) }
        try check(vault.writes == 0 && vault.data == unsupported)
        vault.data = original
        next.resume()
        try next.host(enabled: false, background: false, phone: false)
        let roundTrip = try JSONDecoder().decode(PersonalHostConfiguration.self, from: vault.data!)
        try check(roundTrip.formatVersion == .v1 && roundTrip.consumed == config.consumed)
        try check(roundTrip.peers.first?.id == known.id && roundTrip.peers.first?.key == known.key)
    }
}
