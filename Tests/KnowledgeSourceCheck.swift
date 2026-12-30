import Foundation

@main enum KnowledgeSourceCheck {
    static func main() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let root = base.appendingPathComponent("chosen", isDirectory: true)
        let notes = root.appendingPathComponent("notes", isDirectory: true)
        try manager.createDirectory(at: notes, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let file = notes.appendingPathComponent("one two.md")
        try Data().write(to: file)
        let outside = base.appendingPathComponent("chosen-other", isDirectory: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        let other = outside.appendingPathComponent("one two.md")
        try Data().write(to: other)
        let alias = base.appendingPathComponent("alias")
        try manager.createSymbolicLink(at: alias, withDestinationURL: root)
        try manager.createSymbolicLink(at: root.appendingPathComponent("redirect"), withDestinationURL: outside)
        try manager.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: other)

        func parse(_ reference: String) -> KnowledgeSource? {
            KnowledgeSource(URL(string: "personos-source://" + reference)!)
        }
        for host in ["local", "qpp"] {
            let link = parse(host + "/notes/one%20two.md")!
            precondition(link.resolve(in: root)?.path == file.path)
            precondition(link.resolve(in: alias) == nil)
            precondition(link.resolve(in: file) == nil)
        }
        for path in ["unknown/a", "user@local/a", "local:123/a", "local/", "local//notes/a",
                     "local/../a", "local/%2E%2E/a", "local/./a", "local/%2Fa", "local/a%5Cb",
                     "local/a%00.md", "local/notes/", "local/notes/a?file", "local/a#file"] {
            precondition(parse(path) == nil, path)
        }
        for path in ["link", "redirect/one%20two.md", "notes", "missing", "notes/one%20two.md/a"] {
            precondition(parse("local/" + path)!.resolve(in: root) == nil, path)
        }
        print("PASS local source links, explicit roots, invalid paths and symlinks")
    }
}
