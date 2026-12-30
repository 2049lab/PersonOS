import Darwin
import Foundation

/// Select the paired library once. There is no --host, arbitrary URL or local
/// fallback. The inbox is the only authority for remote visibility.
@MainActor enum NodeLibrary {
    nonisolated private static let help = """
      personos library                                    Open the reader
      personos library search [words] [--scope web] [--limit 20] [--offset 0] [--json]
      personos library search <words> --scope review-v1.<agent>.<scope> [--source codex] [--context-type session]
                              [--intent continue] [--max-chars 4000] [--limit 4] [--json]
      personos library handoff <codex|claude|hermes> <selector> <limit>  Approved project updates as JSON
      personos library get <id> [--json]                  Read text and metadata
      personos library open <id>                          Open the original
      personos library verify <id>                        Hash the original attachment or text
      personos library save <id> <new-file>               Export the original attachment

      Originals    all · web · session · note · file · audio
      Excerpts     memory · library · knowledge · media · matter · goal · person · day
      Read access is granted separately on the inbox. Run in your signed-in session.
    """

    private static func resolve() async throws -> LibraryReader {
        let state = try NodeMain.paired()
        switch try NodeReport.Role.load().mode {
        case "inbox" where state.hosting && state.upstream == nil:
            return await .inbox(state.localLibrary, store: .shared)
        case "node" where !state.hosting:
            guard let upstream = state.upstream, upstream.rights == [.collect] else { break }
            return .remote(try NodeSettings.read().applying(to: upstream))
        default: break
        }
        throw LinkFailure("请先检查此 Mac 的资料库配对。")
    }

    private struct Document: Encodable {
        let item: LibraryItem
        let text: String
    }
    private struct Verification: Encodable {
        let id: String
        let version, bytes: Int
        let part: LibraryPart
        let sha256: String
        let offlineImages: Int?
    }

    static func run(_ arguments: [String]) async throws {
        if arguments == ["help"] || arguments == ["--help"] { print(help); return }
        var args = arguments
        let command = args.isEmpty ? "open" : args.removeFirst()
        let json = (command == "search" || command == "get") && args.last == "--json"
        if json { args.removeLast() }
        switch command {
        case "handoff":
            guard args.count == 3, let agent = LocalAgent(rawValue: args[0]),
                  AgentHandoff.writers.contains(agent), let limit = Int(args[2]) else { throw LinkFailure(help) }
            let read = AgentHandoffRead(route: .node, selector: args[1], limit: limit, receiver: agent)
            _ = try read.request()
            let state = try NodeMain.paired()
            guard try NodeReport.Role.load().mode == "node", !state.hosting,
                  let upstream = state.upstream else { throw LinkFailure(String(localized: "请先连接已授权的接收端。")) }
            let peer = try NodeSettings.read().applying(to: upstream)
            try emit(await read.fromNode(peer))
        case "search":
            let q = try Search(args)
            let hits = try await resolve().search(scope: q.scope, term: q.term, limit: q.limit, offset: q.offset,
                                                  context: q.context)
            if json { try emit(hits); return }
            for hit in hits {
                if !["all","web","file","session","audio","note"].contains(q.scope) {
                    print(plain("\(hit.displayTitle)\n\(hit.text)\n"))
                    continue
                }
                print(plain("\(hit.id)  \(hit.displayTitle)\n  \(hit.kind) · \(hit.source)"))
            }
            if hits.isEmpty { print("未找到匹配的资料。") }
        case "open" where args.count <= 1:
            try await NodeLibraryWindow.run(reader: resolve(), id: args.first)
        case "get" where args.count == 1:
            let reader = try await resolve()
            let item = try await reader.item(args[0])
            let text = try await reader.text(item)
            if json { try emit(Document(item: item, text: text)); return }
            print(plain(([item.title, item.url ?? "", item.note, text]).filter { !$0.isEmpty }.joined(separator: "\n\n")))
        case "verify" where args.count == 1:
            let reader = try await resolve()
            let item = try await reader.item(args[0])
            let part: LibraryPart = item.attachment == nil ? .text : .attachment
            let digest = try await reader.digest(item, part: part)
            try emit(Verification(id: item.id, version: item.version, bytes: item.attachment?.size ?? item.textBytes,
                                  part: part, sha256: digest, offlineImages: item.article?.offline))
        case "save" where args.count == 2 && !args[1].isEmpty:
            let reader = try await resolve()
            let item = try await reader.item(args[0])
            try await reader.export(item, to: URL(fileURLWithPath: args[1]))
            print("已导出附件。")
        default: throw LinkFailure(help)
        }
    }

    private struct Search {
        var term: String
        var scope = "all", limit = 20, offset = 0
        var context: AgentContext?

        init(_ args: [String]) throws {
            var words: [String] = []
            var input = args.makeIterator()
            while let value = input.next() {
                switch value {
                case "--scope":
                    guard let name = input.next() else { throw LinkFailure(help) }
                    scope = name
                case "--source":
                    guard let source = input.next().flatMap(AgentContext.Source.init(rawValue:)) else { throw LinkFailure(help) }
                    if context == nil { context = AgentContext() }
                    context?.source = source
                case "--context-type":
                    guard let kind = input.next().flatMap(AgentContext.Kind.init(rawValue:)) else { throw LinkFailure(help) }
                    if context == nil { context = AgentContext() }
                    context?.type = kind
                case "--intent":
                    guard let intent = input.next().flatMap(AgentContext.Intent.init(rawValue:)) else { throw LinkFailure(help) }
                    if context == nil { context = AgentContext() }
                    context?.intent = intent
                case "--max-chars":
                    guard let chars = input.next().flatMap(Int.init) else { throw LinkFailure(help) }
                    if context == nil { context = AgentContext() }
                    context?.maxChars = chars
                case "--limit":
                    guard let n = input.next().flatMap(Int.init), (1...24).contains(n) else { throw LinkFailure(help) }
                    limit = n
                case "--offset":
                    guard let n = input.next().flatMap(Int.init), (0...1_000_000).contains(n) else { throw LinkFailure(help) }
                    offset = n
                default:
                    guard !value.hasPrefix("--") else { throw LinkFailure(help) }
                    words.append(value)
                }
            }
            term = words.joined(separator: " ")
            if let context {
                guard context.valid, scope.hasPrefix("review-v1."), !term.isEmpty, limit <= 20, offset == 0
                else { throw LinkFailure(help) }
            }
        }
    }

    private static func emit(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(value) + Data([10]))
    }

    private static func plain(_ text: String) -> String {
        String(text.unicodeScalars.filter {
            $0 == "\n" || $0 == "\t" || (!CharacterSet.controlCharacters.contains($0) && !$0.properties.isBidiControl)
        })
    }
}
