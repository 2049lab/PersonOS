import Foundation

@main enum TagChanges {
    static func check(_ ok: Bool, line: Int = #line) throws {
        if !ok { throw LocalFailure("Tag integration failed at line \(line)") }
    }

    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LocalFailure("Use Tests/run.sh") }
        let local = LocalStore()
        let journal = try await local.save("#项目/新书/草稿\n🌿 #项目/新书 #项目组/新书", file: nil)
        _ = try await local.save("新分支 #归档/演示", file: nil)
        let web = Capture(id: UUID().uuidString, kind: "page", url: "https://example.org/article",
                          title: "Sample page", text: "Original #项目/新书/草稿", source: "Browser",
                          note: "My annotation #项目/新书/反馈", tags: ["项目/新书/剪藏"])
        let archive = try Archive()
        _ = try archive.save(web, channel: "browser")
        let sources: Set<String> = ["项目/新书"]
        let paths = try await local.tagDirectory().map(\.path)
        let operation = try TagOperation(kind: .move, sources: sources, target: "归档", directory: paths)
        let stale = try await local.previewTags(operation)
        try check(stale.edits.count == 2)
        try check(stale.edits.first { $0.id == web.id }?.before.text == "")
        _ = try await local.save("Late edit #项目/新书", file: nil)
        do {
            _ = try await local.applyTags(stale)
            throw LocalFailure("An unreviewed record was changed")
        } catch is TagOperation.Problem {}
        try check(try archive.get(web.id)?.note == web.note)
        let moved = try await local.applyTags(local.previewTags(operation))
        try check(moved.saved == 3 && moved.problem == nil)
        let page = try archive.get(web.id)
        try check(page?.text == web.text && page?.title == web.title && page?.url == web.url)
        try check(page?.note == "My annotation #归档/新书/反馈")
        try check(page?.tags.contains("归档/新书/剪藏") == true)
        try check(try archive.get(journal.id)?.text == "#归档/新书/草稿\n🌿 #归档/新书 #项目组/新书")
        try check(try await local.search("#项目").isEmpty)
        try check(try await local.tagProject("归档/新书").count == 3)
        let rename = try TagOperation(kind: .rename, sources: ["归档/新书"], target: "出版",
                                      directory: await local.tagDirectory().map(\.path))
        let renamed = try await local.applyTags(local.previewTags(rename))
        try check(renamed.saved == 3)
        let merge = try TagOperation(kind: .merge, sources: ["归档/出版", "项目组"], target: "归档/演示",
                                     directory: await local.tagDirectory().map(\.path))
        let merged = try await local.applyTags(local.previewTags(merge))
        try check(merged.saved == 3 && merged.problem == nil)
        try check(try await LocalStore().search("#归档/演示").count == 4)
        try check(try archive.get(web.id)?.text == web.text)
        print("PASS Mac tag preview, revalidation, manual notes, annotation-only browser edits, rename, move and merge")
    }
}
