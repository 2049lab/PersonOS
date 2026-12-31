import Foundation

/// Exercise the production picker against temporary checkouts and an isolated home.
enum RepositoryAuthorsCheck {
    static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        func checkout(_ name: String, _ contents: String) throws -> URL {
            let folder = root.appendingPathComponent(name)
            try files.createDirectory(at: folder.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: folder.appendingPathComponent(".git/config"))
            return folder
        }
        func check(_ folders: [URL], _ expected: String?, multiple: Bool = true) async {
            let result = await HubRepositories.suggestedAuthors(folders, home: root, multiple: multiple)
            precondition(result == expected, "Unexpected suggestion for \(folders.map(\.lastPathComponent))")
        }

        let global = root.appendingPathComponent(".gitconfig")
        try Data("[user]\nemail = personal@example.invalid".utf8).write(to: global)
        let work = try checkout("work", """
            [user]
                email = old@example.invalid
            [User]
                Email = "work+git@example.invalid" ; primary
            [remote "origin"]
                email = remote@example.invalid
            """)
        let other = try checkout("other", "[user]\nemail=WORK+git@example.invalid")
        let plain = try checkout("plain", "[core]\nrepositoryformatversion = 0")
        await check([], nil)
        await check([work], "work+git@example.invalid")
        await check([plain, work, other], "personal@example.invalid, work+git@example.invalid")
        await check([plain, work], nil, multiple: false)
        let included = root.appendingPathComponent("ignored")
        try Data("[user]\nemail=included@example.invalid".utf8).write(to: included)
        let indirect = try checkout("indirect", "[include]\npath = \(included.path)")
        await check([indirect], "personal@example.invalid")
        let invalid = try checkout("invalid", "[user]\nemail = a@example.invalid,b@example.invalid")
        await check([invalid], nil)
        let oversized = try checkout("large", "[user]\nemail = large@example.invalid\n#" + String(repeating: "x", count: 70_000))
        await check([oversized], nil)
        let linked = try checkout("linked", "")
        let config = linked.appendingPathComponent(".git/config")
        try files.removeItem(at: config)
        try files.createSymbolicLink(at: config, withDestinationURL: included)
        await check([linked], nil)
        try files.removeItem(at: global)
        try files.createSymbolicLink(at: global, withDestinationURL: included)
        await check([plain], nil)
        await check([work], "work+git@example.invalid")
        print("PASS local Git author selection, precedence, limits and symlink rejection")
    }
}
