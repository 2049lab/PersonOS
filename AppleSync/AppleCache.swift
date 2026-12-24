import Foundation

typealias AppleCache = SealedLocalFile

extension AppleCache {
    static func open(owner: String) throws -> AppleCache {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        #if os(macOS)
        let folder = base.appendingPathComponent("PersonOS/iCloud", isDirectory: true)
        #else
        let folder = base.appendingPathComponent("iCloud", isDirectory: true)
        #endif
        return try Self.open(folder: folder, owner: owner, service: "com.personos.local.apple-cache")
    }

    func load() throws -> AppleReplica { try decode(AppleReplica.self) ?? AppleReplica() }
}
