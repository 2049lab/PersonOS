import XCTest
@testable import PersonOS

final class JournalFeedTests: XCTestCase {
    private let sample = """
        2026-04-05T08:20:53.120000+08:00 user 已经出发
        还要十分钟
        2026-04-05T08:21:02+08:00 participant [图片]
        2026-04-05T08:23:00.001Z participant 到门口等你
        """
    private func row(_ text: String, source: String = "Hi", kind: String = "library",
                     title: String = "Sayver", query: String = "") throws -> JournalRow {
        let item = LinkedItem(id: "x", kind: kind, title: title, text: text, source: source, created: 100)
        return try XCTUnwrap(JournalRow.rows(notes: [], results: [item], filter: .all, query: query).first)
    }

    func testImportedMessagesKeepLineBreaksAndOriginals() throws {
        for source in ["Hi", "飞书", "Sayver"] {
            let entry = try row(sample, source: source)
            let chat = try XCTUnwrap(entry.conversation)
            XCTAssertEqual(chat.messages.map(\.text), ["已经出发\n还要十分钟", "[图片]", "到门口等你"])
            XCTAssertEqual(chat.messages.map(\.mine), [true, false, false])
            XCTAssertEqual(chat.preview.map(\.id), [0, 2])
            XCTAssertEqual(entry.item.text, sample)
            XCTAssertEqual(entry.feedTime.count, 5)
            XCTAssertEqual(entry.feedSource, source)
        }
    }

    func testDoNotReadRolesOutOfOrdinaryTextOrDates() throws {
        XCTAssertNil(try row(sample, kind: "note").conversation)
        XCTAssertNil(try row(sample, source: "REDoc").conversation)
        XCTAssertNil(try row("2026-04-05T08:20:00Z 阶段目标").conversation)
        XCTAssertNil(try row("2026-20-40T88:73:00Z participant 无效日期").conversation)
        XCTAssertNil(try row("笔记\n" + sample).conversation)
        let value = try row("2026-04-05T08:20:53Z user 计划 12:30 起飞\nuser 的时间表")
        XCTAssertEqual(value.conversation?.messages.first?.text, "计划 12:30 起飞\nuser 的时间表")
    }

    func testSearchAndTruncatedExcerptsDoNotClaimTotal() throws {
        let text = sample + "\n2026-04-05T10:30:55Z participant 到站"
        let chat = try XCTUnwrap(row(text, query: "到站").conversation)
        XCTAssertTrue(chat.preview.contains { $0.text == "到站" })
        let long = String((text + String(repeating: "长", count: 8000)).prefix(8000))
        XCTAssertTrue(try XCTUnwrap(row(long).conversation).excerpt)
        XCTAssertEqual(try row("2026-04-05T08:21:02Z participant [图片]").conversation?.preview.count, 1)
    }

    func testOnlyRepeatedPlaceholderRowsFromOneDayAreFolded() {
        let rows: [JournalRow] = (0..<7).map { n in
            let id = "r\(n)"
            let title = (n == 1 || n == 2) ? "同名群聊" : "Sayver · 未命名人物"
            let created: Double = 180_000 - (n == 6 ? 86_400 : Double(n))
            let item = LinkedItem(id: id, kind: "library", title: title, text: n == 4 ? "家人" : "朋友",
                                  source: n == 5 ? "Hi" : "Sayver", created: created)
            return JournalRow(id: .mac(id), item: item)
        }
        let groups = JournalGroup.timeline(rows, fold: true)
        XCTAssertEqual(groups.count, 6)
        XCTAssertEqual(groups[0].members.map(\.id), [.mac("r0"), .mac("r3")])
        XCTAssertEqual(groups.filter { $0.day != nil }.count, 2)
        XCTAssertEqual(JournalGroup.timeline(rows, fold: false).count, 7)
        XCTAssertEqual(Set(groups.flatMap { $0.members.map(\.id) }), Set(rows.map(\.id)))
    }

    func testSpeakerLabelsUseScalarOffsetsAndStayWithTheirSender() throws {
        let raw = ["user 已经出发👩‍🚀\n换行", "participant [图片]", "participant [图片]", "participant 收到"]
        var body = ""
        var names = [String: String]()
        for (i, turn) in raw.enumerated() {
            if !body.isEmpty { body += "\n" }
            names[String(body.unicodeScalars.count)] = ["本人", "甲", "乙", "甲"][i]
            body += "2026-04-05T08:21:02Z " + turn
        }
        let item = LinkedItem(id: "chat", kind: "library", title: "出行", text: body, source: "Hi",
                              created: 99, speakerNames: names)
        let chat = try XCTUnwrap(JournalConversation(item, query: "收到"))
        XCTAssertEqual(chat.messages.map(\.speaker), [nil, "甲", "乙", "甲"])
        XCTAssertEqual(chat.expandedPreview.count, 4)
        XCTAssertEqual(chat.preview.first?.speaker, "甲")
        XCTAssertNil(try row(body).conversation?.messages.last?.speaker)
    }

    func testShortNamesAvoidCollisionsAndKeepOriginals() throws {
        let date = Date()
        func turn(_ id: Int, _ sender: String) -> JournalConversation.Message {
            .init(id: id, sent: date, mine: false, speaker: sender, text: "集合")
        }
        let lines = JournalConversation.Line.compact([turn(0, "甲（摄影）"), turn(1, "乙(组长)"), turn(2, "甲（后勤）")])
        XCTAssertEqual(lines.map(\.displayName), ["甲（摄影）", "乙", "甲（后勤）"])
        XCTAssertEqual(lines[1].speaker, "乙(组长)")
    }

    func testFeedCompactsAttachmentsAndSuppressesSensitivePreviews() throws {
        let lines = ["[图片]", "[图片]", "短信验证码 123456，请勿泄露", "下午见", "已经出门"]
        let raw = lines.map { "2026-04-05T08:21:02Z participant " + $0 }.joined(separator: "\n")
        let chat = try XCTUnwrap(row(raw).conversation)
        XCTAssertEqual(chat.messages.map(\.text), lines)
        XCTAssertEqual(chat.preview.map(\.text), ["下午见", "已经出门"])
        XCTAssertEqual(chat.expandedPreview.map(\.text), ["2 张图片", "验证码消息已隐藏", "下午见", "已经出门"])
        XCTAssertEqual(try row("2026-04-05T08:21:02Z participant Your verification code is 9876")
            .conversation?.preview.first?.text, "验证码消息已隐藏")
    }

    func testAttachmentBreaksAndRawTranscript() throws {
        let times = ["23:56", "23:58", "00:01", "01:45"]
        let raw = times.enumerated().map { i, time in
            let date = Calendar.current.date(from: DateComponents(year: 2026, month: 4, day: i < 2 ? 5 : 6,
                                                                  hour: Int(time.prefix(2)), minute: Int(time.suffix(2))))!
            return "\(date.ISO8601Format()) user [图片]"
        }.joined(separator: "\n")
        let chat = try XCTUnwrap(row(raw).conversation)
        XCTAssertEqual(chat.messages.count, 4)
        XCTAssertEqual(chat.transcript.map(\.text), ["2 张图片", "图片", "图片"])
        XCTAssertEqual(chat.transcript.map(\.id), [0, 2, 3])
    }

    func testFoldOnlyContiguousUntitledMacCameraPhotos() {
        let photos = (0..<8).map { n -> JournalRow in
            let id = "p\(n)"
            let item = LinkedItem(id: id, kind: "photo", title: n == 3 ? "旅行" : "IMG_012\(n).PNG",
                                  text: n == 5 ? "选这张" : "", source: "照片", created: n == 7 ? 89000 : 180000)
            return JournalRow(id: n == 2 ? .phone(UUID()) : .mac(id), item: item)
        }
        let groups = JournalGroup.timeline(photos, fold: true)
        XCTAssertEqual(groups.map { $0.members.count }, [2, 1, 1, 1, 1, 1, 1])
        XCTAssertEqual(groups.flatMap { $0.members.map(\.id) }, photos.map(\.id))
        XCTAssertEqual(JournalGroup.timeline(photos, fold: false).count, photos.count)
    }

    func testStickersAndBreaksDoNotDisplaceContent() throws {
        let raw = ["[sticker]", "下午见", "[表情]", "已经出门"]
            .map { "2026-04-05T08:21:02Z participant " + $0 }.joined(separator: "\n")
        let chat = try XCTUnwrap(row(raw).conversation)
        XCTAssertEqual(chat.preview.map(\.text), ["下午见", "已经出门"])
        XCTAssertEqual(chat.expandedPreview.map(\.text), ["表情", "下午见", "表情", "已经出门"])
        let doc = "# 笔记\n<redoc-highlight>\n[图片]\n**要点**\n<br/>\n后续安排\n</redoc-highlight>"
        let entry = try row(doc, source: "REDoc", title: "笔记")
        XCTAssertEqual(entry.presentation(expanded: false).summary, "要点\n后续安排")
        XCTAssertEqual(entry.item.text, doc)
        let sayver = try row("与{{me}}同行", source: "Sayver", title: "旅伴")
        XCTAssertEqual(sayver.presentation(expanded: false).summary, "与我同行")
    }

    func testDocumentPreviewDropsTableSyntaxOnlyForConnectorExcerpt() throws {
        let md = "# 周计划\n\n| 事项 | 负责人 |<br/> \n| --- | :---: |\n| **拍摄** | 小明 |\n\n交付 [草稿](https://example.org)"
        let entry = try row(md, source: "REDoc", title: "周计划")
        XCTAssertEqual(entry.presentation(expanded: false).summary, "事项 · 负责人\n拍摄 · 小明\n交付 草稿")
        XCTAssertEqual(entry.item.text, md)
        XCTAssertEqual(try row("链接\n[https://example.org/doc)", source: "REDoc")
            .presentation(expanded: false).summary, "链接\nexample.org")
        XCTAssertTrue(try row(md, source: "REDoc", kind: "note").presentation(expanded: false).summary.contains("| ---"))
    }
}
