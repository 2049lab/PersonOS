import Foundation

extension LocalStore {
    func scanPhoto(_ id: String, force: Bool = false) async throws -> Bool {
        guard let input = try archive().pendingPhotos(id: id, force: force, limit: 1).first else { return false }
        let result = try await PhotoRecognizer.shared.recognize(input)
        try Task.checkCancellation()
        return try archive().storePhoto(input, status: result.status, passages: result.passages)
    }

    /// Work in small pages so searches and permission changes can interrupt a historical pass.
    func scanPhotoPage(limit: Int) async throws -> Int {
        let candidates = try archive().pendingPhotos(limit: limit)
        var count = 0
        for input in candidates {
            try Task.checkCancellation()
            if try await scanPhoto(input.id) { count += 1 }
        }
        return count
    }

    func photoRecognitionStatus(_ capture: Capture) throws -> String? {
        guard let item = capture.itemID, let version = capture.itemVersion else { return nil }
        return try archive().photoState(id: capture.id, item: item, version: version)?["status"]
    }
}
