import Foundation

extension LocalStore {
    /// A photo is a separate local-only manual entry. Never update an existing note or re-export its text.
    func pairedPhoto(_ photo: JournalPhoto, bytes: Data?, peer: String) throws -> Bool {
        let archive = try archive()
        guard try archive.allowed("manual") else { throw LinkFailure(String(localized: "Mac 已暂停手记接收。")) }
        let id = "iphone-photo-" + Library.hash(peer + ":" + photo.id.uuidString)
        try archive.db.run("CREATE TABLE IF NOT EXISTS phone_photo_receipts(item TEXT PRIMARY KEY)")
        if try archive.get(id) == nil {
            guard try archive.db.run("SELECT item FROM phone_photo_receipts WHERE item=?", [id]).isEmpty,
                  try archive.db.run("SELECT item FROM journal_bin WHERE item=?", [id]).isEmpty else {
                throw LinkFailure(String(localized: "照片已在 Mac 上移除。"))
            }
            guard let bytes else { return false }
            let record = Capture(id: id, kind: "journal", url: "", title: "iPhone 照片", text: "",
                                 source: "iPhone", attachment: try PhonePhotoInbox.filename(for: bytes))
            try archive.save(record, channel: "manual", image: bytes, syncJournal: false)
        }
        guard let saved = try archive.get(id), saved.kind == "journal", let path = saved.blobPath,
              let url = Library.url(path, under: Library.kristal),
              try url.resourceValues(forKeys: [.fileSizeKey]).fileSize == photo.count,
              try JournalPhoto(id: photo.id, bytes: Data(contentsOf: url)) == photo else {
            throw LinkFailure(String(localized: "Mac 上的照片与所选原件不一致。"))
        }
        try archive.db.run("INSERT OR IGNORE INTO phone_photo_receipts VALUES(?)", [id])
        return true
    }
}
