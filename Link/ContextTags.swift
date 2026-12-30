import Foundation

/// Tags travel in the text. A slash separates path components, never a fuzzy prefix.
/// Keep URL fragments, Markdown headings, C# and malformed paths out of the tag list.
enum ContextTags {
    private static let component = #"[\p{L}\p{N}_][\p{L}\p{N}\p{M}_-]*"#
    private static let boundary = #"(?<![\p{L}\p{N}_/#＃=&?%-])[#＃]"#
    private static let pattern = component + "(?:/" + component + ")*"
    private static let tag = try! NSRegularExpression(pattern: boundary + "(" + pattern + #")(?![\p{L}\p{N}\p{M}_/-])"#)
    private static let editing = try! NSRegularExpression(pattern: "[#＃](?:" + pattern + "/?)?")
    private static let typing = try! NSRegularExpression(pattern: boundary + "((?:" + pattern + #"/?)?)\z"#)

    static func occurrences(in text: String) -> [(range: NSRange, path: String)] {
        guard text.contains("#") || text.contains("＃") else { return [] }
        let raw = text as NSString
        return tag.matches(in: text, range: NSRange(location: 0, length: raw.length)).compactMap { match in
            guard match.range.length <= 257 else { return nil }
            let path = raw.substring(with: match.range(at: 1)).precomposedStringWithCanonicalMapping
            guard path.split(separator: "/").count <= 16 else { return nil }
            return (match.range, path)
        }
    }

    static func paths(in text: String) -> [String] {
        var seen = Set<String>()
        return occurrences(in: text).compactMap { seen.insert($0.path.lowercased()).inserted ? $0.path : nil }
    }

    static func fragment(in text: String) -> String? {
        let raw = text as NSString
        guard let match = typing.firstMatch(in: text, range: NSRange(location: 0, length: raw.length)),
              match.range.length <= 257 else { return nil }
        return raw.substring(with: match.range(at: 1))
    }

    static func lineage(_ path: String) -> [String] {
        var result = [String]()
        for part in path.split(separator: "/") {
            result.append((result.last.map { $0 + "/" } ?? "") + part)
        }
        return result
    }

    static func filter(_ query: String) -> String? {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.hasPrefix("#") || value.hasPrefix("＃") else { return nil }
        let term = value.hasSuffix("/") ? String(value.dropLast()) : value
        guard let path = paths(in: term).first, path == term.dropFirst() else { return nil }
        return path
    }

    static func matches(_ path: String, in text: String) -> Bool {
        let key = path.lowercased()
        return paths(in: text).contains { $0.lowercased() == key || $0.lowercased().hasPrefix(key + "/") }
    }

    /// Completing inside a tag replaces its trailing components but leaves the next word intact.
    static func completion(in text: String, replacing prefix: NSRange, with path: String)
        -> (range: NSRange, replacement: String) {
        let raw = text as NSString
        let search = NSRange(location: prefix.location, length: raw.length - prefix.location)
        let token = editing.firstMatch(in: text, options: .anchored, range: search)?.range ?? prefix
        let range = token.length > prefix.length ? token : prefix
        let following = raw.substring(from: NSMaxRange(range)).first
        let space = !path.hasSuffix("/") && following?.isWhitespace != true && following?.isPunctuation != true
        return (range, "#" + path + (space ? " " : ""))
    }

    static func directoryTerm(_ text: String) -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.first == "#" || value.first == "＃" ? String(value.dropFirst()) : value
    }

    static func suggestions(for prefix: String, paths: [String]) -> [String] {
        let key = prefix.lowercased()
        var seen = Set<String>()
        var direct = [String](), nested = [String]()
        for path in paths {
            let label = path.lowercased()
            guard seen.insert(label).inserted else { continue }
            if label.hasPrefix(key) { direct.append(path) }
            else if !key.contains("/"), label.contains("/" + key) { nested.append(path) }
        }
        return direct + nested
    }
}

/// Only author-owned fields enter a plan. Imported text never passes through the rewriter.
struct TagDocument: Equatable, Identifiable, Sendable {
    let id, revision, title, source: String
    var text: String
    var annotation: String = ""
    var tags: [String] = []

    var inline: [String] { ContextTags.paths(in: text + "\n" + annotation) }
    var paths: [String] { (tags + inline).flatMap(ContextTags.lineage) }
}

struct TagOperation: Equatable, Sendable {
    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case rename = "重命名", move = "移动", merge = "合并"
        var id: String { rawValue }
    }
    struct Rule: Equatable, Identifiable, Sendable {
        let path, destination: String
        var id: String { path.lowercased() }
    }
    struct Problem: LocalizedError {
        let text: String
        init(_ text: String) { self.text = text }
        var errorDescription: String? { text }
    }

    let kind: Kind
    let rules: [Rule]
    var paths: [String] { rules.map(\.id) }
    var destinations: [String] { rules.map(\.destination) }

    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && ContextTags.filter("#" + value) == value
    }

    /// Rename one leaf, move branches under a parent, or fold selected branches into an existing path.
    init(kind: Kind, sources: Set<String>, target: String, directory: [String]) throws {
        let input = ContextTags.directoryTerm(target).precomposedStringWithCanonicalMapping
        guard !sources.isEmpty else { throw Problem(String(localized: "请选择要整理的标签。")) }
        guard sources.count <= 100 else { throw Problem(String(localized: "一次最多选择 100 个分支。")) }
        let index = Dictionary(directory.map { ($0.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        guard sources.allSatisfy({ Self.valid($0) && index[$0.lowercased()] != nil }) else {
            throw Problem(String(localized: "标签已变化或格式不支持，请重新选择。"))
        }
        let selected = Set(sources.map { $0.lowercased() })
        guard selected.count == sources.count, !selected.contains(where: {
            ContextTags.lineage($0).dropLast().contains(where: selected.contains)
        }) else { throw Problem(String(localized: "选择父标签后会包含所有下级，请取消重复选择。")) }
        guard kind == .move && input.isEmpty || Self.valid(input) else {
            throw Problem(String(localized: "请输入有效的标签路径。每级可用文字、数字、下划线和短横线。"))
        }
        if kind == .rename, sources.count != 1 || input.contains("/") {
            throw Problem(String(localized: "重命名只能选一个分支并修改末级名称。"))
        }
        if kind == .merge, index[input.lowercased()] == nil { throw Problem(String(localized: "请选择已有的目标标签。")) }
        let parent = index[input.lowercased()] ?? input
        var routes = [Rule]()
        var seen = Set<String>()
        for source in sources.sorted() {
            var parts = source.components(separatedBy: "/")
            let leaf = parts.removeLast()
            let destination: String
            switch kind {
            case .rename: destination = (parts + [input]).joined(separator: "/")
            case .move: destination = parent.isEmpty ? leaf : parent + "/" + leaf
            case .merge: destination = parent
            }
            let key = destination.lowercased()
            guard Self.valid(destination) else { throw Problem(String(localized: "目标标签超过 16 级或 256 个字符。")) }
            guard source != destination, kind == .rename || source.lowercased() != key else {
                throw Problem(String(localized: "目标位置包含原标签，请选择其他位置。"))
            }
            guard !ContextTags.lineage(key).dropLast().contains(where: selected.contains) else {
                throw Problem(String(localized: "不能移入选中分支的下级。"))
            }
            if kind != .merge, (index[key] != nil && key != source.lowercased()) || !seen.insert(key).inserted {
                throw Problem(String(localized: "目标位置存在同名分支。若要合并，请选择「合并」。"))
            }
            routes.append(Rule(path: source, destination: destination))
        }
        self.kind = kind
        rules = routes
    }

    func rewrite(path: String) throws -> String {
        let key = path.lowercased()
        guard let rule = rules.first(where: { key == $0.id || key.hasPrefix($0.id + "/") }) else { return path }
        let count = rule.path.split(separator: "/").count
        let tail = path.components(separatedBy: "/").dropFirst(count)
        let next = ([rule.destination] + tail).joined(separator: "/")
        guard Self.valid(next) else { throw Problem(String(localized: "下级标签将超过 16 级或 256 个字符，请缩短目标路径。")) }
        return next
    }

    func rewrite(text: String) throws -> String {
        let buffer = NSMutableString(string: text)
        for token in ContextTags.occurrences(in: text).reversed() {
            let next = try rewrite(path: token.path)
            if next != token.path {
                buffer.replaceCharacters(in: NSRange(location: token.range.location + 1, length: token.range.length - 1),
                                         with: next)
            }
        }
        return buffer as String
    }
}

struct TagPreview: Equatable, Sendable {
    struct Edit: Identifiable, Equatable, Sendable {
        let before, after: TagDocument
        let paths: [TagOperation.Rule]
        var id: String { before.id }
    }
    let operation: TagOperation
    let edits: [Edit]

    init(_ operation: TagOperation, documents: [TagDocument]) throws {
        self.operation = operation
        var changes = [Edit]()
        for document in documents.sorted(by: { $0.id < $1.id }) {
            var seen = Set<String>()
            var routes = [TagOperation.Rule]()
            for path in document.tags + document.inline where seen.insert(path.lowercased()).inserted {
                let next = try operation.rewrite(path: path)
                if next != path { routes.append(.init(path: path, destination: next)) }
            }
            guard !routes.isEmpty else { continue }
            var updated = document
            updated.text = try operation.rewrite(text: document.text)
            updated.annotation = try operation.rewrite(text: document.annotation)
            seen.removeAll()
            updated.tags = try document.tags.map { try operation.rewrite(path: $0) }
                .filter { seen.insert($0.lowercased()).inserted }
            changes.append(Edit(before: document, after: updated, paths: routes))
        }
        self.edits = changes
    }

    func revalidate(documents: [TagDocument], directory: [String]) throws {
        guard let first = operation.rules.first else { throw TagOperation.Problem(String(localized: "没有选择标签。")) }
        var parts = first.destination.components(separatedBy: "/")
        let leaf = parts.removeLast()
        let input = switch operation.kind {
        case .rename: leaf
        case .move: parts.joined(separator: "/")
        case .merge: first.destination
        }
        let check = try TagOperation(kind: operation.kind, sources: Set(operation.rules.map(\.path)),
                                     target: input, directory: directory)
        guard try TagPreview(check, documents: documents) == self else {
            throw TagOperation.Problem(String(localized: "标签或资料已变更，请重新预览。"))
        }
    }
}

struct TagOutcome: Sendable {
    let saved: Int
    let problem: String?
    var summary: String {
        if let problem { return String(localized: "已更新 \(saved.formatted()) 条。\(problem)") }
        return String(localized: "已更新 \(saved.formatted()) 条资料")
    }
}
