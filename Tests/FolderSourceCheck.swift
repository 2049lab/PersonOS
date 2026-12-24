import Foundation

@main
struct FolderSourceCheck {
    static func main() throws {
        let fm = FileManager.default
        let fixture = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: fixture, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fixture) }
        let root = fixture.appendingPathComponent("课程")
        func put(_ path: String, _ body: String) throws {
            let file = root.appendingPathComponent(path)
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(body.utf8).write(to: file)
        }
        try put("README.md", "# 管理课\n练习反馈\napi_key: FAKE_NEVER_SEND\n## 总论")
        try put("units/one.ts", """
        const entry = {
          title: "处理绩效",
          caseStudy: {
            title: "历史人物和事件",
            story: [
          },
          subtitle: "落实责任"
        };
        eval("DO_NOT_RUN")
        """)
        try put(".private/data.txt", "skip")
        try put("node_modules/thirdparty/data.md", "skip")
        try put("credentials.json", "skip")
        try put("auth.json", "skip")
        try put("backup/old.md", "skip")
        try put("out/one.html", "<script>fake()</script><h1>如何反馈</h1><p>说明</p>")
        let outside = fixture.appendingPathComponent("external.txt")
        try Data("outside".utf8).write(to: outside)
        try fm.createSymbolicLink(at: root.appendingPathComponent("external.md"), withDestinationURL: outside)
        try fm.linkItem(at: outside, to: root.appendingPathComponent("external2.md"))
        let cards = (1...540).map { n in
            #"{"id":"\#(n)","title":"知识点\#(n)","definition":"具体定义","internal":"DO_NOT_INCLUDE"}"#
        }.joined(separator: "\n")
        try put("旧卡片.jsonl", cards)
        try put("记录.jsonl", #"{"role":"user","content":"DO_NOT_INCLUDE"}"#)
        let snapshot = try FolderSnapshot.scan(root)
        precondition(snapshot.files.count == 4)
        let catalog = snapshot.files.first { $0.path.hasSuffix(".jsonl") }!
        precondition(catalog.records.count == 540 && catalog.records.last?.title == "知识点540")
        precondition(catalog.partial && !catalog.text.contains("DO_NOT_INCLUDE"))
        precondition(snapshot.files[0].path == "README.md")
        precondition(!snapshot.files[0].text.contains("NEVER_SEND"))
        precondition(snapshot.files[0].headings.map(\.title) == ["管理课", "总论"])
        let ts = snapshot.files.first { $0.path.hasSuffix(".ts") }!
        precondition(ts.records.map(\.title) == ["处理绩效"])
        precondition(ts.text.contains("历史人物") && !ts.text.contains("DO_NOT_RUN"))
        let page = snapshot.files.first { $0.path.hasSuffix(".html") }!
        precondition(page.title == "如何反馈" && !page.text.contains("fake"))
        precondition(snapshot.files.allSatisfy { !$0.path.hasPrefix("/") && !$0.text.contains("outside") })
        try put("a/01.md", "chapter one")
        try put("a/02.md", "chapter two")
        try put("b/01.md", "another subject")
        let mixed = try FolderSnapshot.scan(root)
        let sampled = mixed.files.map(\.path).filter { $0.hasPrefix("a/") || $0.hasPrefix("b/") }
        precondition(sampled == ["a/01.md", "b/01.md", "a/02.md"])
        print("PASS folder scope, balanced sampling, card index, case boundaries, headings, redaction, links")
    }
}
