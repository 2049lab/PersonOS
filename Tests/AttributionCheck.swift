import SwiftUI

// Only the host types surrounding the actual StoryWorker and the review sheet are stubbed.
enum Library {
    static let base = URL(fileURLWithPath: CommandLine.arguments[1])
    static let support = base.appendingPathComponent("support")
    static let kristal = base.appendingPathComponent("archive")
    static let media = base.appendingPathComponent("media")
}
enum WorkerRuntime {
    static func python(for script: URL) -> URL { URL(fileURLWithPath: CommandLine.arguments[2]) }
}
struct LocalFailure: Error { init(_ reason: String) {} }
struct LocalStore {
    static let shared = LocalStore()
    var vectors: Self { self }
    func story(request: StoryWorker.Request) async throws -> StoryReply { fail("Unexpected retrieval") }
}
struct Placeholder: Decodable, Sendable {}
typealias ContextSpan = Placeholder
typealias ContextDay = Placeholder
typealias DecisionTopic = Placeholder
typealias MemoryReflection = Placeholder
final class PersonModel: ObservableObject {
    let canPresent = true
    var localAccess: Self { self }
    var personalHost: Self { self }
    var remoteView = false
    var browsing = false
}
struct DecisionCitation {
    let id, title, source: String
    let at: Double
    let offset: Int
    let original: String?
    let anchor: String
}
struct DecisionOriginal: View {
    let citation: DecisionCitation
    let stamp: String
    let open: (String) -> Void
    var body: some View { Text(verbatim: citation.anchor) }
}

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("Attribution check failed: " + message + "\n").utf8))
    exit(1)
}

private func require(_ value: Bool, line: Int = #line) {
    if !value { fail("line \(line)") }
}

@main
struct AttributionCheck {
    @MainActor static func main() async {
        do { try await run() }
        catch { fail(String(describing: type(of: error))) }
    }

    @MainActor static func run() async throws {
        let state = try await StoryWorker.call("status")
        guard let stamp = state.stamp else { fail("Missing synthetic index") }
        func read(_ change: AttributionChange? = nil) async throws -> AttributionPage {
            let result = try await StoryWorker.call("attribution", id: stamp, attribution: change)
            guard result.status == "ready", let page = result.attribution else { fail(result.status) }
            return page
        }
        let initial = try await read()
        if CommandLine.arguments.last == "cross" {
            let json = try String(contentsOf: Library.base.appendingPathComponent("chat.json"), encoding: .utf8)
            let page = try await read(.init(operation: "importFeishu", revision: initial.revision, ids: [], value: json))
            guard let work = page.matches("小香").first, let wechat = page.people.first(where: { $0.name == "WeChat" }),
                  let feishu = page.matches("香香").first, let example = wechat.evidence.first else {
                fail("Missing cross-platform evidence")
            }
            require(page.importedFeishu && page.matches("天香").count == 3)
            require(page.suggestions.contains { $0.partner(work.id) == wechat.id && $0.reason == "intro" })
            require(page.suggestions.contains { $0.partner(work.id) == feishu.id && $0.reason == "context" })
            let conversation = try await StoryWorker.call("person_original", id: example.source)
            require(conversation.conversation?.contains(where: { $0.quote == example.quote }) == true)
            let first = try await read(.init(operation: "merge", revision: page.revision, ids: [wechat.id], value: work.id))
            let second = try await read(.init(operation: "merge", revision: first.revision, ids: [feishu.id], value: work.id))
            let reopened = try await read()
            require(reopened.matches("天香").count == 2 && reopened.matches("香香").first?.id == work.id)
            require(reopened.matches("青岚航线").map(\.id) == [work.id])
            guard let group = reopened.roots.first(where: { $0.id == work.id })?.combined else { fail("No composite") }
            require(group.common.contains("青岚航线"))
            require(group.contexts.contains { $0.kind == "care" && $0.sources == ["WeChat"] })
            require(group.contexts.contains { $0.kind == "decide" && $0.sources == ["Hi"] })
            require(second.ownerProfiles.count == 3 && second.ownerCombined.contexts.contains { $0.kind == "care" })
            let dir = try await StoryWorker.call("person_list", mode: 4, query: "香香")
            guard let entry = dir.items?.first else { fail("Missing merged directory entry") }
            require(dir.personRevision == reopened.revision && entry.id == "person:" + work.id.prefix(44))
            let history = try await StoryWorker.call("person_detail", mode: 4, id: entry.id)
            require(Set(history.steps?.map(\.name) ?? []) == ["Hi", "WeChat", "FeishuImport"])
            let saved = try await StoryWorker.call("person_saved", id: "person:" + wechat.id.prefix(44))
            require(saved.items?.first?.id == entry.id)
            let separated = try await read(.init(operation: "split", revision: second.revision, ids: [wechat.id], value: nil))
            require(separated.roots.count == 3 && !separated.suggestions.contains { $0.partner(work.id) == wechat.id })
            let restored = try await read(.init(operation: "undo", revision: separated.revision, ids: [], value: nil))
            require(restored.roots.count == 2)
            let removed = try await read(.init(operation: "removeFeishu", revision: restored.revision, ids: [], value: nil))
            require(!removed.importedFeishu && removed.matches("香香").isEmpty)
            print("PASS  Tianxiang: WeChat, Hi, Feishu, contextual matches, profiles, evidence, split, undo and removal")
            return
        }
        require(initial.roots.count == 2 && initial.matches("小川").count == 1)
        let ids = initial.roots.map(\.id)
        let changed = try await read(.init(operation: "merge", revision: initial.revision, ids: [ids[1]], value: ids[0]))
        require(changed.canUndo && changed.roots.count == 1 && changed.matches("小川").first?.id == ids[0])
        let e = changed.people[1].evidence[0]
        let original = try await StoryWorker.call("detail", mode: 2, id: e.source, offset: e.offset)
        require(original.stamp == stamp && original.steps?.first?.body.contains(e.quote) == true)
        let undone = try await read(.init(operation: "undo", revision: changed.revision, ids: [], value: nil))
        require(undone.roots.count == 2 && !undone.canUndo)
        let selected = undone.passages[0]
        let assigned = try await read(.init(operation: "assign", revision: undone.revision,
                                            ids: [selected.id], value: "Alpine North"))
        require(assigned.passages.first?.project == "Alpine North")
        let direction = try await StoryWorker.call("evolution", query: "Alpine North")
        guard let group = direction.groups?.first, let statement = group.stages.first?.events.first else {
            fail("Reviewed group is missing")
        }
        require(group.title == "Alpine North" && group.state == "已校正" && group.count == 1)
        require(statement.id == selected.id && statement.citation.anchor == selected.quote)
        let stale = try await StoryWorker.call("attribution", id: stamp, attribution:
            .init(operation: "exclude", revision: undone.revision, ids: [selected.id], value: nil))
        require(stale.status == "changed" && stale.attribution == nil)
        let english = AttributionText.resource.path(forResource: "Attribution", ofType: "strings",
                                                     inDirectory: nil, forLocalization: "en")
        require(english != nil && AttributionText.resource != Bundle.main)
        print("PASS  Swift editor, worker, current evidence, grouping, undo, revisions and resources")
    }
}
