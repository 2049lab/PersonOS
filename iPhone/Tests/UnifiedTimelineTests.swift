import XCTest
@testable import PersonOS

final class UnifiedTimelineTests: XCTestCase {
    private let key = UUID()
    private var date: Date { Date(timeIntervalSince1970: 1_780_272_000) }
    private var phone: HandNote { HandNote(id: key, created: date, text: "相同的文字 #旅行/散步") }
    private var mac: LinkedItem {
        LinkedItem(id: key.uuidString, kind: "web", title: "剪藏", text: phone.text,
                   source: "网页", created: date.timeIntervalSince1970 + 1)
    }
    private var apple: AppleNote {
        AppleNote(id: key, title: "散步", text: phone.text, source: "手记",
                  created: date.addingTimeInterval(2), updated: date.addingTimeInterval(10))
    }

    private func hosted(_ category: String = "document", level: Int = 1) -> CloudRecord {
        CloudRecord(id: key.uuidString, title: "", body: phone.text, category: category, source: "导入",
                    createdAt: "2026-06-01T00:00:03.500Z",
                    updatedAt: "", status: "active", fields: [.init(label: "位置", value: "东湖")],
                    level: level, subject: nil, capture: nil, origin: nil)
    }

    private func rows(_ scope: ItemScope, query: String = "") -> [JournalRow] {
        JournalRow.rows(notes: [phone], results: [mac, mac], filter: scope, query: query,
                        apple: [apple], cloud: [hosted()])
    }

    func testIndependentSpacesAndChronologicalMerge() {
        XCTAssertEqual(rows(.all).map(\.id), [.cloud(key.uuidString), .apple(key), .mac(key.uuidString), .phone(key)])
        XCTAssertEqual(rows(.phone).map(\.id), [.phone(key)])
        XCTAssertEqual(rows(.mac).map(\.id), [.mac(key.uuidString)])
        XCTAssertEqual(rows(.apple).map(\.id), [.apple(key)])
        XCTAssertEqual(rows(.hosted).map(\.id), [.cloud(key.uuidString)])
        for scope in [ItemScope.phone, .apple, .hosted] { XCTAssertTrue(scope.macScopes.isEmpty) }
        XCTAssertEqual(ItemScope.all.macScopes, [.all, .media, .library])
    }

    func testTimelineSearchAndTagBoundaries() {
        for source in [ItemScope.apple, .hosted, .phone] {
            XCTAssertEqual(rows(source, query: "#旅行").count, 1)
            XCTAssertTrue(rows(source, query: "#旅").isEmpty)
        }
        XCTAssertEqual(rows(.hosted, query: "东湖").count, 1)
        XCTAssertTrue(rows(.apple, query: "东湖").isEmpty)
    }

    func testSensitiveBodyIsAbsentFromRowsEvenWhenItMatchesSearch() throws {
        for level in [2, 3] {
            let list = JournalRow.rows(notes: [], results: [], filter: .hosted, query: "相同",
                                       cloud: [hosted(level: level)])
            let row = try XCTUnwrap(list.first)
            XCTAssertEqual(row.level, level)
            XCTAssertEqual(row.item.title, "未命名资料")
            XCTAssertTrue(row.item.text.isEmpty)
            XCTAssertTrue(row.presentation(expanded: false).summary.isEmpty)
        }
    }

    func testOnlyMemoryRecordsJoinOverviewAndNoCloudRowsLeakIntoMacCategories() {
        let cloud = [hosted("memory")]
        XCTAssertTrue(JournalRow.rows(notes: [phone], results: [], filter: .memory, query: "",
                                      apple: [apple], cloud: [hosted()]).isEmpty)
        XCTAssertEqual(JournalRow.rows(notes: [phone], results: [], filter: .memory, query: "",
                                       apple: [apple], cloud: cloud).map(\.id), [.cloud(key.uuidString)])
        XCTAssertEqual(ItemScope.memories.dropFirst().map(\.name), ["项目","目标","人物","认知","画像","主线","知识"])
        for scope in Array(ItemScope.memories.dropFirst()) + ItemScope.stories {
            XCTAssertEqual(scope.macScopes, [scope])
            XCTAssertTrue(JournalRow.rows(notes: [phone], results: [], filter: scope, query: "",
                                          apple: [apple], cloud: cloud).isEmpty)
        }
    }

    func testMacOffsetsDoNotCountCloudRecordsOrLoseOverlappingRows() {
        var page = MacJournalPage()
        page.receive(Array(repeating: mac, count: MacJournalPage.limit), appending: false)
        XCTAssertTrue(page.more)
        XCTAssertEqual(page.items.count, MacJournalPage.limit)
        XCTAssertEqual(JournalRow.rows(notes: [], results: page.items, filter: .all, query: "",
                                       apple: [apple], cloud: [hosted()]).count, 3)
        page.receive([mac], appending: true)
        XCTAssertFalse(page.more)
        XCTAssertEqual(page.items.count, MacJournalPage.limit + 1)
        page.receive([], appending: false)
        XCTAssertTrue(page.items.isEmpty)
    }

    func testPreviewsKeepMeaningAndDropOnlyRepeatedHeadings() {
        func example(_ title: String, _ body: String, _ source: String = "主线 · 自动整理") -> JournalRow {
            JournalRow(id: .mac("demo"), item: .init(id: "demo", kind: "memory", title: title,
                       text: body, source: source, created: date.timeIntervalSince1970))
        }
        XCTAssertEqual(example("周末", "周末出门走走。").presentation(expanded: false).summary, "周末出门走走。")
        XCTAssertEqual(example("周末", "周末\n\n去看展。\n带上相机。").presentation(expanded: false).summary, "去看展。\n带上相机。")
        XCTAssertEqual(example("周末", " 周末 ").presentation(expanded: false).summary, "")
        XCTAssertEqual(example("周末", "周末").categoryLabel, "主线")
        XCTAssertNil(example("周末", "", "其他设备").categoryLabel)
        XCTAssertNil(example("周末", "", "记忆").categoryLabel)
        XCTAssertEqual(example("访谈", "进行中\n\n周一采访。", "项目").categoryLabel, "项目")
    }

    func testFullCloudDatesRequireBothDateAndTime() {
        XCTAssertEqual(CloudTimestamp.parse("2026-06-01T00:00:03.500Z"), date.addingTimeInterval(3.5))
        XCTAssertEqual(CloudTimestamp.parse("2026-06-01T00:00:03Z"), date.addingTimeInterval(3))
        XCTAssertNil(CloudTimestamp.parse("00:00:03.500"))
    }

    func testTagsLeaveThePreviewWithoutRewritingSentencesOrLinks() {
        let value = JournalPreview(title: "", text: "去公园。 #生活/散步\n#周末 #周末")
        XCTAssertEqual(value.heading, "去公园。")
        XCTAssertEqual(value.paths, ["生活/散步", "周末"])
        let web = JournalPreview(title: "地图", text: "地图\n参见 https://example.org/#east #旅行")
        XCTAssertEqual(web.summary, "参见 https://example.org/#east")
        XCTAssertEqual(web.paths, ["旅行"])
        XCTAssertEqual(JournalPreview(title: "", text: "跟 #小林 去看展。 #周末").heading, "跟 #小林 去看展。")
        XCTAssertEqual(JournalPreview(title: "", text: "#周末").heading, "")
        XCTAssertEqual(JournalPreview(title: "", text: "#周末").paths, ["周末"])
        XCTAssertEqual(JournalPreview(title: "手记 #一次", text: "手记 #一次\n明早见。 #二次").paths, ["一次", "二次"])
    }

    func testEveryCaptureTypeHasAReadableCard() throws {
        let types = ["web", "file", "audio", "video", "image", "session", "library",
                     "document", "identity", "todo", "memory", "futureSource"]
        for kind in types {
            let record = hosted(kind)
            let row = try XCTUnwrap(JournalRow.rows(notes: [], results: [], filter: .all, query: "", cloud: [record]).first)
            XCTAssertNotNil(row.typeIcon)
            XCTAssertFalse(row.presentation(expanded: false).heading.isEmpty)
            XCTAssertEqual(row.timestamp.count, 16)
        }
        XCTAssertTrue(ItemScope.file.includes(record: hosted("document")))
        XCTAssertTrue(ItemScope.session.includes(record: hosted("conversation")))
        XCTAssertFalse(ItemScope.note.includes(record: hosted("memory")))
        XCTAssertTrue(ItemScope.attachments.macScopes.isEmpty)
        let body = String(repeating: "记录 ", count: 500) + "#知行/阅读"
        XCTAssertTrue(JournalPreview(title: "", text: body).clipped)
        let expanded = JournalPreview(title: "", text: body, expanded: true)
        XCTAssertFalse(expanded.clipped)
        XCTAssertEqual(expanded.paths, ["知行/阅读"])
    }

    func testAttachmentsUseLocalFiltersAndFilenameSearch() throws {
        let audio = try JournalAttachment(.init(kind: .audio, name: "练习.m4a", data: Data([0])))
        let recording = HandNote(id: UUID(), created: date, text: "", attachment: audio)
        let results = JournalRow.rows(notes: [phone, recording], results: [mac], filter: .attachments,
                                      query: "练习", cloud: [hosted("audio")])
        XCTAssertEqual(results.map(\.id), [.phone(recording.id)])
        XCTAssertTrue(ItemScope.audio.includes(note: recording))
        XCTAssertFalse(ItemScope.file.includes(note: recording))
        XCTAssertFalse(ItemScope.attachments.includes(note: phone))
    }

    func testClippingsDoNotTurnThirdPartyTextIntoPersonalTags() {
        let item = LinkedItem(id: "clip", kind: "web", title: "一篇文章", text: "我写的 #阅读\n\n原文 #别人的标签",
                              source: "浏览器", created: 12, originalURL: "https://mp.weixin.qq.com/s/demo",
                              ownerTags: ["阅读"])
        let row = JournalRow(id: .mac("clip"), item: item)
        let preview = row.presentation(expanded: false)
        XCTAssertEqual(preview.paths, ["阅读"])
        XCTAssertTrue(preview.summary.contains("原文 #别人的标签"))
        XCTAssertEqual(preview.links.first?.site, "微信公众号")
        XCTAssertTrue(JournalRow(id: .cloud("x"), item: item, level: 2).presentation(expanded: false).links.isEmpty)
        XCTAssertNil(JournalLink("file:///tmp/note"))
        XCTAssertNil(JournalLink("https://user:password@example.org"))
        XCTAssertNotEqual(JournalLink("https://mp.weixin.qq.com.example.org/")?.site, "微信公众号")
    }

    func testPastedLinksStayReadableSearchableAndKeepTheirDestination() throws {
        let link = "https://mp.weixin.qq.com/s/test?scene=3&item=1#read"
        let note = HandNote(id: key, created: date, text: "城市里的树\n" + link + " #阅读/城市")
        let result = JournalRow.rows(notes: [phone, note], results: [], filter: .web, query: "weixin")
        let preview = try XCTUnwrap(result.first).presentation(expanded: false)
        XCTAssertEqual(preview.paths, ["阅读/城市"])
        XCTAssertEqual(preview.links.first?.url.absoluteString, link)
        XCTAssertEqual(preview.heading, "城市里的树")
        XCTAssertFalse(preview.summary.contains("https://"))
        XCTAssertEqual(result.first?.item.text, note.text)
    }
}
