import Foundation

extension NodeSettings {
    static var file: URL {
        if ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil {
            return NodeMain.root.appendingPathComponent("node.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/personos/node.json")
    }

    static func read() throws -> Self {
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw LinkFailure("Cannot open node.json. Run personos pair or check its permissions.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              let data = try handle.read(upToCount: maxBytes + 1), let value = decode(data)
        else { throw LinkFailure("Check node.json. Use personos doctor for help.") }
        try value.validate()
        return value
    }

    var agents: Set<LocalAgent> { Set(sources.compactMap(LocalAgent.init(rawValue:))) }

    func validate() throws {
        guard PersonalHostWire.accepts(host) else { throw LinkFailure("Choose a private host or MagicDNS name.") }
        guard (5...1440).contains(minutes) else { throw LinkFailure("Choose an interval from 5m to 24h.") }
        guard valid, agents.count == sources.count else { throw LinkFailure("Invalid sources, history, folders or device name.") }
    }

    func applying(to peer: PersonalHostPeer) throws -> PersonalHostPeer {
        try validate()
        guard agents.isSubset(of: peer.sources) else { throw LinkFailure("Authorize new sources with personos source enable.") }
        for agent in agents where peer.newSessionsOnly?.contains(agent) == true && history?[agent.id] != .new {
            throw LinkFailure("Use personos history to explicitly authorize earlier sessions.")
        }
        var result = peer
        result.sources = agents
        result.address = host
        return result
    }

    func save(onlyIfMissing: Bool = false) throws {
        try validate()
        try FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self) + Data([10])
        guard data.count <= Self.maxBytes else { throw LinkFailure("node.json is too large.") }
        try data.write(to: Self.file, options: onlyIfMissing ? .withoutOverwriting : .atomic)
    }
}
