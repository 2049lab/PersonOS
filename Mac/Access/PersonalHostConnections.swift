import Foundation

/// Export an explicitly approved text snapshot. No account tokens, external
/// links, filesystem paths, conversation-store cursors, or executable inputs.
struct PersonalHostConnectionPacket: Codable, Sendable {
    let source: String
    let id: String
    let title: String
    let text: String
    let modified: Double

    static let labels = WorkerSource.labels
    var digest: String {
        Library.hash([source, id, title, text, String(modified.bitPattern)].map { "\($0.utf8.count):\($0)" }.joined())
    }

    func validate() throws {
        guard Self.labels[source] != nil, id.wholeMatch(of: #/[a-f0-9]{64}/#) != nil,
              (1...4096).contains(title.utf8.count), !title.utf8.contains(0),
              (1...524288).contains(text.utf8.count), !text.utf8.contains(0),
              (0...253402300799).contains(modified) else { throw LinkFailure(String(localized: "连接器资料无效。")) }
    }
}

extension LocalStore {
    func acceptConnection(_ packet: PersonalHostConnectionPacket, from device: UUID) throws -> PersonalHostFolderReceipt {
        try packet.validate()
        let a = try archive()
        let id = "connector-studio-" + Library.hash(device.uuidString + "/" + packet.source + "/" + packet.id)
        guard try a.allowed("files"), try a.allowed("restore:" + id),
              let source = PersonalHostConnectionPacket.labels[packet.source] else { throw LinkFailure(String(localized: "连接器导入已暂停。")) }
        let row = Capture(id: id, kind: "file", url: "", title: packet.title, text: packet.text,
                          source: source, occurred: packet.modified > 0 ? packet.modified : nil)
        let digest = packet.digest
        let changed: Bool
        if case .duplicate = try importStatus(row, digest: digest) {
            changed = false
        } else {
            changed = try storeImported(row, file: nil, digest: digest, batch: nil)
            if changed { try a.log("access", "Mac 同步 · " + device.uuidString, id) }
        }
        return PersonalHostFolderReceipt(id: packet.id, digest: digest, next: packet.text.utf8.count,
                                   committed: true, changed: changed)
    }
}
