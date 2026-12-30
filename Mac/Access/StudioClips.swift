import Foundation

/// Acknowledges only the sender's snapshot. Never expose host paths or local IDs.
struct StudioClipReceipt: Codable, Sendable {
    let id: String
    let digest: String
    let committed: Bool
    let changed: Bool
}

extension LocalStore {
    func acceptClip(_ packet: StudioClipPacket, from device: UUID,
                    authorize: @MainActor @Sendable () throws -> Void) async throws -> StudioClipReceipt {
        let library = try archive()
        // Opening the archive can outlive the listener or its approval.
        try await authorize()
        try Task.checkCancellation()
        let changed = try library.acceptClip(packet, from: device)
        return StudioClipReceipt(id: packet.id, digest: packet.digest, committed: true, changed: changed)
    }
}
