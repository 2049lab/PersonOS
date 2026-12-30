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
    func story(request: StoryWorker.Request) async throws -> StoryReply { fatalError("Unexpected retrieval") }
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

@main
struct AttributionCheck {
    @MainActor static func main() async throws {
        let state = try await StoryWorker.call("status")
        guard let stamp = state.stamp else { fatalError("Missing synthetic index") }
        func read(_ change: AttributionChange? = nil) async throws -> AttributionPage {
            let result = try await StoryWorker.call("attribution", id: stamp, attribution: change)
            guard result.status == "ready", let page = result.attribution else { fatalError(result.status) }
            return page
        }
        let initial = try await read()
        precondition(initial.roots.count == 2 && initial.matches("小川").count == 1)
        let ids = initial.roots.map(\.id)
        let changed = try await read(.init(operation: "merge", revision: initial.revision, ids: [ids[1]], value: ids[0]))
        precondition(changed.canUndo && changed.roots.count == 1 && changed.matches("小川").first?.id == ids[0])
        let e = changed.people[1].evidence[0]
        let original = try await StoryWorker.call("detail", mode: 2, id: e.source, offset: e.offset)
        precondition(original.stamp == stamp && original.steps?.first?.body.contains(e.quote) == true)
        let undone = try await read(.init(operation: "undo", revision: changed.revision, ids: [], value: nil))
        precondition(undone.roots.count == 2 && !undone.canUndo)
        let selected = undone.passages[0]
        let assigned = try await read(.init(operation: "assign", revision: undone.revision,
                                            ids: [selected.id], value: "Alpine North"))
        precondition(assigned.passages.first?.project == "Alpine North")
        let direction = try await StoryWorker.call("evolution", query: "Alpine North")
        guard let group = direction.groups?.first, let statement = group.stages.first?.events.first else {
            fatalError("Reviewed group is missing")
        }
        precondition(group.title == "Alpine North" && group.state == "已校正" && group.count == 1)
        precondition(statement.id == selected.id && statement.citation.anchor == selected.quote)
        let stale = try await StoryWorker.call("attribution", id: stamp, attribution:
            .init(operation: "exclude", revision: undone.revision, ids: [selected.id], value: nil))
        precondition(stale.status == "changed" && stale.attribution == nil)
        let english = AttributionText.resource.path(forResource: "Attribution", ofType: "strings",
                                                     inDirectory: nil, forLocalization: "en")
        precondition(english != nil && AttributionText.resource != Bundle.main)
        print("PASS  Swift editor, worker, current evidence, grouping, undo, revisions and resources")
    }
}
