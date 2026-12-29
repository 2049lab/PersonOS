import AppKit
import SwiftUI

@main
struct ImportCenterCheck {
    static func expect(_ ok: Bool, _ detail: String) throws {
        guard ok else { throw LocalFailure("Import check failed: \(detail)") }
    }

    @MainActor static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else {
            throw LocalFailure("Isolated home required")
        }
        let store = LocalStore()
        if let render = ProcessInfo.processInfo.environment["IMPORT_UI_PREVIEW"] {
            _ = NSApplication.shared
            let model = PersonModel()
            let view = NSHostingView(rootView: ImportCenter(m: model).preferredColorScheme(.light))
            let size = view.fittingSize
            view.frame = NSRect(origin: .zero, size: size)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw LocalFailure("Render failed")
            }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: render))
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let a = folder.appendingPathComponent("one.md")
        let b = folder.appendingPathComponent("two.md")
        try Data("local words".utf8).write(to: a)
        try fm.copyItem(at: a, to: b)
        try fm.createSymbolicLink(at: folder.appendingPathComponent("alias.md"), withDestinationURL: a)
        try Data("never".utf8).write(to: folder.appendingPathComponent(".env"))
        let initial = try await ImportPlan.prepare(.folder, [folder], store: store)
        try expect(initial.newCount == 1 && initial.duplicates == 1, "identical files within a batch")
        try expect(try await store.search("local words").isEmpty, "preview is read-only")
        let done = try await initial.commit(store: store)
        try expect(done.added == 1 && done.updated == 0, "first import")
        try expect(try await store.search("local words").count == 1, "searchable text")
        let again = try await ImportPlan.prepare(.files, [b], store: store)
        try expect(again.duplicates == 1 && again.newCount == 0, "repeat across routes")
        let linkedID = "folder-" + Library.hash("previously imported")
        try expect(
            try await !store.importFolderFile(b, id: linkedID, title: "two.md", digest: Library.hash("local words")),
            "connecting a previously imported directory")
        let hidden = folder.appendingPathComponent(".protected")
        let link = folder.appendingPathComponent("linked")
        try fm.createSymbolicLink(at: link, withDestinationURL: folder)
        for dir in [Library.support.appendingPathComponent("source"), hidden, link] {
            if dir != link { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            let nested = dir.appendingPathComponent("private.md")
            try Data("sensitive".utf8).write(to: nested)
            for target in [dir, nested] {
                var accepted = false
                do {
                    _ = try await ImportPlan.prepare(.files, [target], store: store)
                    accepted = true
                } catch is LocalFailure {}
                try expect(!accepted, "private paths and linked parents")
            }
        }
        try Data("second version".utf8).write(to: a)
        let changed = try await ImportPlan.prepare(.files, [a], store: store)
        try Data("third version".utf8).write(to: a)
        let invalid = try await changed.commit(store: store)
        try expect(invalid.failed == 1 && invalid.added == 0, "file changed since preview")
        let id = "folder-" + Library.hash("id")
        let digest = Library.hash("third version")
        let first = try await store.importFolderFile(a, id: id, title: "doc.md", digest: digest)
        try expect(first, "first folder import")
        try expect(try await !store.importFolderFile(a, id: id, title: "doc.md", digest: digest), "unchanged")
        try expect(try await store.importFolderFile(a, id: id, title: "renamed.md", digest: digest), "rename")
        try expect(try await store.search("third version").count == 1, "rename uses same id")
        try await store.removeForImportTest(id)
        try expect(try await !store.importFolderFile(a, id: id, title: "doc.md", digest: digest), "do not restore")
        try await store.access("files", enable: false)
        do {
            _ = try await store.importFolderFile(a, id: "folder-" + Library.hash("blocked"), title: "doc.md", digest: digest)
            throw LocalFailure("Import check failed: paused")
        } catch let error as LocalFailure where error.message.contains("暂停") {}
        try await store.access("files", enable: true)
        try expect(try await store.importHistory().count == 2, "receipts")
        let csv = folder.appendingPathComponent("export.csv")
        try Data("title,body\nSample,papercrane\n".utf8).write(to: csv)
        let table = try await ImportPlan.prepare(.format(.table), [csv], store: store)
        let receipt = try await table.commit(store: store)
        try expect(receipt.added == 1, "table records")
        try expect(try await store.search("papercrane").count == 1, "table search")
        try expect(try await store.importedTitles(receipt.id).count == 1, "receipt links")
        let repeated = try await ImportPlan.prepare(.format(.table), [csv], store: store)
        try expect(repeated.duplicates == 1, "repeat table")
        let event = folder.appendingPathComponent("schedule.ics")
        func calendar(_ title: String) async throws -> ImportPlan {
            let ics =
                "BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:one@example.invalid\nDTSTART:20241209T150000Z\nSUMMARY:\(title)\nEND:VEVENT\nEND:VCALENDAR\n"
            try Data(ics.utf8).write(to: event)
            return try await ImportPlan.prepare(.format(.calendar), [event], store: store)
        }
        let before = try await calendar("Draft")
        let later = try await calendar("Reviewed")
        try expect(try await later.commit(store: store).added == 1, "stable calendar ID")
        try expect(try await before.commit(store: store).failed == 1, "concurrent insert")
        let edit = try await calendar("Updated")
        try expect(edit.changed == 1, "detected revision")
        let otherEdit = try await calendar("Approved")
        try expect(try await otherEdit.commit(store: store).updated == 1, "expected update")
        try expect(try await edit.commit(store: store).failed == 1, "concurrent edit")
        let removed = try await calendar("Pending")
        try await store.removeForImportTest(removed.rows[0].capture.id)
        try expect(try await removed.commit(store: store).failed == 1, "concurrent removal")
        print("Import center checks passed")
    }
}

extension LocalStore {
    func removeForImportTest(_ id: String) throws { try archive().remove(id) }
}
