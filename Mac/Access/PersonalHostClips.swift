import Foundation

/// Acknowledges only the sender's snapshot. Never expose host paths or local IDs.
struct PersonalHostClipReceipt: Codable, Sendable {
    let id: String
    let digest: String
    let committed: Bool
    let changed: Bool
}

extension LocalStore {
    func clipImportAllowed() throws -> Bool {
        try policyDB().run("SELECT value FROM policy WHERE key='browser'").first?["value"] != "off"
    }

    func receiveClip(_ request: PersonalHostCall, from device: UUID,
                    authorize: @MainActor @Sendable () throws -> Void) async throws -> PersonalHostClipReceipt {
        let library = try archive()
        // Opening the archive can outlive the listener or its approval.
        try await authorize()
        try Task.checkCancellation()
        switch request {
        case let .clip(packet):
            let changed = try library.acceptClip(packet, from: device)
            return PersonalHostClipReceipt(id: packet.id, digest: packet.digest, committed: true, changed: changed)
        case let .withdrawClip(removal):
            let changed = try library.withdrawClip(removal, from: device)
            return PersonalHostClipReceipt(id: removal.id, digest: removal.digest, committed: true, changed: changed)
        default: throw LinkFailure()
        }
    }
}
