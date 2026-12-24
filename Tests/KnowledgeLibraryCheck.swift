import AppKit
import SwiftUI

/// Exercise the Swift bridge with an isolated home and a real local Kristal edition.
@main @MainActor enum KnowledgeLibraryCheck {
    static func check(_ ok: Bool, _ shelf: KnowledgeShelf, line: Int = #line) throws {
        if !ok { throw LocalFailure("Library check failed at \(line). \(shelf.cardsError ?? "")") }
    }

    static func checkWindow(_ shelf: KnowledgeShelf) throws {
        var catalog = shelf.catalog
        try check(catalog.allSatisfy { $0.collectedAt != nil }, shelf)
        let dates: [Double?] = [10, 20, 15, nil, 13, 25, 16]
        for index in catalog.indices { catalog[index].collectedAt = dates[index] }
        let interval = DateInterval(start: Date(timeIntervalSince1970: 10), duration: 10)
        let window = KnowledgeCardWindow(interval, catalog: catalog, library: shelf.library)
        try check(window.ids == ["x0", "x2", "x4", "x6"], shelf)
        try check(window.visible == 3 && window.undated == 1, shelf)
        let json = try window.filter(shelf.cardsJSON!)
        struct Card: Decodable { let id: String }
        let cards = try JSONDecoder().decode([Card].self, from: Data(json.utf8))
        try check(cards.map(\.id) == ["x0", "x2", "x4"], shelf)
        let outline = KnowledgeOutline(shelf: shelf, original: shelf.library)
        try check(outline.ids == ["x0","x2","x1","x4","x3","x5"], shelf)
    }

    static func snapshot<V: View>(_ content: V, _ name: String, width: CGFloat, height: CGFloat) async throws {
        guard let folder = ProcessInfo.processInfo.environment["POS_LIBRARY_SCREENSHOTS"] else { return }
        let rect = NSRect(x: -8000, y: -8000, width: width, height: height)
        let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: content.environment(\.locale, Locale(identifier: "zh_CN")).background(Color.white))
        window.contentView = view
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(400))
        if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
        }
        window.orderOut(nil)
    }

    static func main() async throws {
        guard ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil else { throw LocalFailure("Isolated home required") }
        NSApplication.shared.setActivationPolicy(.accessory)
        let shelf = KnowledgeShelf()
        let source = Library.support.appendingPathComponent("fixture.jsonl")
        let examples = ["时间序列动量", "成交量与流动性", "波动率", "均线与滤波", "市场状态", "价格变化", "数据去重"]
        let lines = try examples.enumerated().map { index, name in
            try JSONEncoder().encode(["id": "x\(index)", "title": name, "content": "示例 \(index)"])
        }
        try Data(lines.joined(separator: [10])).write(to: source)
        guard let plan = await shelf.preview(source) else { throw LocalFailure(shelf.cardsError ?? "Missing preview") }
        try check(plan.added == 7 && plan.updates.isEmpty, shelf)
        await shelf.add(source, plan: plan)
        try check(shelf.catalog.count == 7 && shelf.libraryID == nil, shelf)
        let draft = KnowledgeOutline(shelf: shelf, original: nil)
        try check(draft.name.isEmpty && draft.ids.isEmpty && draft.source.count == 7, shelf)
        draft.ids = ["x2", "x4"]
        try check(shelf.libraries.isEmpty && draft.ids == ["x2", "x4"], shelf)
        try check(await shelf.save(nil, name: "量化知识库", ids: ["x0","x2","x1","x4","x3","x5"]), shelf)
        let first = shelf.library!
        try check(await shelf.save(nil, name: "入门版", ids: ["x1","x0"]), shelf)
        let second = shelf.library!
        try check(!shelf.cardsJSON!.contains("示例 2"), shelf)
        let choice = KristalLibrary.Choice(id: second.id, name: second.name)
        let initial = try await KristalLibrary.evidence("时间序列动量", in: choice)
        try check(initial.map(\.id) == ["knowledge:x0"], shelf)
        let queries = QuestionSources(store: .shared, memory: .init(transient: []),
                                     sessions: { fatalError("Unexpected timeline access") },
                                     library: choice, initial: initial)
        for field in [["overview": "profile"], ["date": "2025-01-12"]] {
            try check(try await queries.search(field).isError, shelf)
        }
        let outside = try await queries.search(["query": "波动率"])
        try check(!outside.isError && !outside.text.contains("示例 2") && queries.references.count == 1, shelf)
        let inside = try await queries.search(["query": "流动性"])
        try check(inside.text.contains("[2]") && inside.text.contains("示例 1"), shelf)
        try check(try await queries.search(["query": "时间序列动量"]).text.contains("[1]"), shelf)
        try check(await shelf.save(second, name: "进阶版", ids: ["x2"]), shelf)
        do {
            _ = try await KristalLibrary.evidence("波动率", in: choice)
            throw LocalFailure("Stale selection returned initial excerpts")
        } catch let error as LocalFailure where error.localizedDescription.contains("重新选择") {}
        do {
            _ = try await queries.search(["query": "波动率"])
            throw LocalFailure("Stale selection returned follow-up excerpts")
        } catch let error as LocalFailure where error.localizedDescription.contains("重新选择") {}
        try check(queries.references.count == 2, shelf)
        let reopened = KnowledgeShelf()
        await reopened.select(first.id)
        try check(reopened.library?.cardIDs == first.cardIDs, reopened)
        try checkWindow(reopened)
        try await snapshot(KnowledgeLibraryBar(shelf: reopened), "bar", width: 780, height: 44)
        try await snapshot(KnowledgeLibraryEditor(shelf: reopened, original: first), "edit", width: 744, height: 552)
        try await snapshot(KnowledgeLibraryEditor(shelf: reopened, original: nil), "create", width: 744, height: 552)
        try check(await reopened.save(first, name: "研究", ids: ["x0","x2","x1"]), reopened)
        let exported = Library.support.appendingPathComponent("selected.jsonl")
        await reopened.export(reopened.library!, to: exported)
        let records = try String(contentsOf: exported, encoding: .utf8).split(separator: "\n").map {
            try JSONDecoder().decode([String:String].self, from: Data($0.utf8))["id"]!
        }
        try check(records == ["x0", "x2", "x1"], reopened)
        await reopened.remove(second)
        try check(reopened.libraryID == nil && reopened.catalog.count == 7 && reopened.libraries.count == 1, reopened)
        print("PASS library creation, overlapping members, ordered reading, restart, edit, export and delete")
    }
}
