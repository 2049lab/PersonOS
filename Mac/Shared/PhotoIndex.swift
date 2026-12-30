import Darwin
import Foundation

/// This cache is disposable. The SDK blob and user-supplied text never change during recognition.
struct PhotoInput: Sendable {
    let id, item, version, blob: String
    init(_ row: DBRow) {
        id = row["id"]
        item = row["item_id"]
        version = row["version"]
        blob = row["blob_path"]
    }

    var url: URL? {
        guard blob.wholeMatch(of: #/files\/blobs\/blob_[a-zA-Z0-9_-]{1,120}/#) != nil else { return nil }
        let url = Library.kristal.appendingPathComponent(blob)
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0 else { return nil }
        return url
    }
}

extension Archive {
    static let visibleFileMedia = """
        channel='files' AND media_passages IS NOT NULL AND blob_path<>''
        AND NOT EXISTS (SELECT 1 FROM policy WHERE value='off' AND
            key IN ('files','local-journal:'||originals.id,'restore:'||originals.id))
        """
    static let visiblePhoto = visibleFileMedia + " AND kind='file' AND mime_type LIKE 'image/%'"
    static let photoIdentity = """
        v.source=originals.id AND v.item=originals.item_id AND v.revision=originals.version
        AND v.blob=originals.blob_path
        """
    static let photoCache = Library.support.appendingPathComponent("LocalPhotoVision-v1.sqlite3")

    /// Never keep the derived database attached while waiting on another worker or while
    /// committing an original. A missing cache must not disable text-only search.
    func withPhotoCache<T>(create: Bool = false, _ body: (Bool) throws -> T) throws -> T {
        let path = Self.photoCache.path
        var info = stat()
        if lstat(path, &info) != 0 {
            guard errno == ENOENT else { throw CocoaError(.fileReadNoPermission) }
            if !create { return try body(false) }
            // Opening and closing an already active SQLite file can drop another
            // connection's advisory locks. Only create a new, private file here.
            let fd = open(path, O_RDWR | O_NOFOLLOW_ANY | O_CLOEXEC | O_CREAT | O_EXCL, 0o600)
            if fd >= 0 { close(fd) }
            guard lstat(path, &info) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        }
        let valid = info.st_mode & S_IFMT == S_IFREG
            && info.st_uid == getuid() && info.st_nlink == 1 && info.st_mode & 0o077 == 0
        guard valid else { throw CocoaError(.fileReadNoPermission) }
        try db.run("ATTACH DATABASE ? AS local_photo", [path])
        defer { _ = try? db.run("DETACH DATABASE local_photo") }
        if create || info.st_size == 0 {
            try db.run("""
                CREATE TABLE IF NOT EXISTS local_photo.images(
                    source TEXT PRIMARY KEY, item TEXT NOT NULL, revision INTEGER NOT NULL,
                    blob TEXT NOT NULL, token TEXT NOT NULL, status TEXT NOT NULL, passages TEXT NOT NULL)
                """)
        }
        return try body(true)
    }

    func clearPhotoCache(id: String? = nil) {
        // Visibility and identity are checked again by every reader even if cleanup is interrupted.
        try? withPhotoCache { attached in
            guard attached else { return }
            try db.run("PRAGMA local_photo.secure_delete=ON")
            if let id {
                try db.run("DELETE FROM local_photo.images WHERE source=?", [id])
            } else {
                try db.run("""
                    DELETE FROM local_photo.images AS v WHERE NOT EXISTS (
                      SELECT 1 FROM originals WHERE \(Self.visiblePhoto) AND \(Self.photoIdentity))
                    """)
            }
        }
    }

    func pendingPhotos(id: String? = nil, force: Bool = false, limit: Int = 16) throws -> [PhotoInput] {
        try refresh()
        guard try allowed("files") else { return [] }
        return try withPhotoCache { attached in
            let current = attached && !(force && id != nil) ? """
                AND NOT EXISTS (SELECT 1 FROM local_photo.images v WHERE \(Self.photoIdentity))
                """ : ""
            return try db.run("""
                SELECT id,item_id,version,blob_path FROM originals WHERE \(Self.visiblePhoto)
                \(id == nil ? "" : "AND id=?") \(current) ORDER BY updated DESC, id LIMIT \(limit)
                """, id.map { [$0] } ?? []).map(PhotoInput.init)
        }
    }

    func storePhoto(_ input: PhotoInput, status: String, passages: String) throws -> Bool {
        try refresh()
        guard try allowed("files") else { return false }
        return try withPhotoCache(create: true) { _ in
            // Visibility, SDK revision and blob are rechecked after the slow Vision call.
            try db.write {
                let token = UUID().uuidString
                try db.run("""
                    INSERT OR REPLACE INTO local_photo.images(source,item,revision,blob,token,status,passages)
                    SELECT id,item_id,version,blob_path,?,?,? FROM originals
                    WHERE \(Self.visiblePhoto) AND id=? AND item_id=? AND version=? AND blob_path=?
                    """, [token, status, passages, input.id, input.item, input.version, input.blob])
                return try !db.run("SELECT 1 FROM local_photo.images WHERE source=? AND token=?", [input.id, token]).isEmpty
            }
        }
    }

    func photoState(id: String, item: String, version: Int) throws -> DBRow? {
        try refresh()
        return try withPhotoCache { attached in
            guard attached else { return nil }
            return try db.run("""
                SELECT v.status,v.token FROM originals JOIN local_photo.images v ON \(Self.photoIdentity)
                WHERE \(Self.visiblePhoto) AND id=? AND item_id=? AND version=?
                """, [id, item, String(version)]).first
        }
    }
}
