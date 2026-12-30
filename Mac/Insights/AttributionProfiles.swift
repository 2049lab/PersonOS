import SwiftUI
import UniformTypeIdentifiers

extension AttributionPage {
    struct Profile: Decodable, Sendable, Identifiable {
        struct Facet: Decodable, Sendable, Identifiable {
            let kind: String
            let count: Int
            let evidence: [Evidence]
            var id: String { kind }
        }
        let name: String
        let start, end: Double
        let count: Int
        let topics: [String]
        let facets: [Facet]
        let recent: [Evidence]
        var id: String { name }
    }

    struct Combined: Decodable, Sendable {
        struct Context: Decodable, Sendable, Identifiable {
            let kind: String
            let sources: [String]
            let shared: Bool
            var id: String { kind }
        }
        struct Scene: Decodable, Sendable, Identifiable {
            struct Observation: Decodable, Sendable, Identifiable {
                let kind: String
                let evidence: Evidence
                var id: String { kind }
            }
            let id: String
            let observations: [Observation]
        }

        let common: [String]
        let contexts: [Context]
        let scenes: [Scene]
    }

    struct Suggestion: Decodable, Identifiable, Sendable {
        let id, left, right, reason: String
        let ambiguous: Bool
        let shared: [String]
        let evidence: [Evidence]

        func partner(_ current: String) -> String? {
            if current == left { return right }
            return current == right ? left : nil
        }

        var explanation: String {
            if ambiguous { return AttributionText.value("多人符合相同线索，请逐一核对") }
            if reason == "intro" { return AttributionText.value("对方提到了另一个平台的称呼") }
            if reason == "alias" { return AttributionText.value("称呼和谈到的内容相符") }
            return AttributionText.value("多条对话线索相符")
        }
    }
}

extension AttributionText {
    static func observation(_ key: String) -> String {
        switch key {
        case "decide": return AttributionText.value("明确决策或提出要求")
        case "deliver": return AttributionText.value("讨论进度与交付")
        case "care": return AttributionText.value("关心对方的生活和休息")
        case "help": return AttributionText.value("主动提出帮忙")
        case "invite": return AttributionText.value("发出邀约")
        case "consult": return AttributionText.value("征询意见")
        default: return AttributionText.value("对话线索")
        }
    }
}

struct CombinedPortrait: View {
    let summary: AttributionPage.Combined
    let show: (AttributionPage.Evidence) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(AttributionText.value("综合画像")).font(.headline)
            if !summary.common.isEmpty {
                Text(AttributionText.value("共同话题") + "  " + summary.common.joined(separator: " · "))
            }
            ForEach(summary.scenes) { scene in
                VStack(alignment: .leading, spacing: 5) {
                    Text(scene.id == "work" ? AttributionText.value("谈到工作时") : AttributionText.value("谈到日常生活时"))
                        .fontWeight(.medium)
                    ForEach(scene.observations) { observation in
                        let event = observation.evidence
                        Button { show(event) } label: {
                            HStack {
                                Text(AttributionText.observation(observation.kind))
                                Spacer()
                                Text(AttributionText.sourceName(event.name)).foregroundStyle(.secondary)
                                Image(systemName: "arrow.up.right").font(.caption)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(event.quote)
                    }
                }.padding(.vertical, 3)
            }
            if !summary.contexts.isEmpty {
                DisclosureGroup(AttributionText.value("比较各来源的表达")) {
                    ForEach([true, false], id: \.self) { shared in
                        let list = summary.contexts.filter { $0.shared == shared }
                        if !list.isEmpty {
                            Text(shared ? AttributionText.value("多个平台都出现") : AttributionText.value("目前只在一个平台看到"))
                                .font(.caption).foregroundStyle(.secondary).padding(.top, 5)
                            ForEach(list) { context in
                                HStack {
                                    Text(AttributionText.observation(context.kind))
                                    Spacer()
                                    Text(context.sources.map(AttributionText.sourceName).joined(separator: " · "))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            Text(AttributionText.value("只概括可核对的发言，不能据此判断一个人的固定性格。"))
                .font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SourcePortrait: View {
    let profile: AttributionPage.Profile
    let show: (AttributionPage.Evidence) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(AttributionText.sourceName(profile.name)).fontWeight(.medium)
                Text(Date(timeIntervalSince1970: profile.start), format: .dateTime.year().month().day())
                if profile.start != profile.end {
                    Text(verbatim: "–")
                    Text(Date(timeIntervalSince1970: profile.end), format: .dateTime.year().month().day())
                }
            }.font(.callout).foregroundStyle(.secondary)
            if !profile.topics.isEmpty {
                Text(verbatim: profile.topics.joined(separator: " · ")).textSelection(.enabled)
            }
            ForEach(profile.facets) { facet in
                DisclosureGroup {
                    ForEach(facet.evidence) { event in
                        Button { show(event) } label: {
                            Text(verbatim: event.quote).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.link)
                    }
                } label: {
                    Text(AttributionText.observation(facet.kind) + "  ·  " + String(facet.count))
                }
            }
            if profile.facets.isEmpty {
                ForEach(profile.recent.prefix(1)) { event in
                    Button { show(event) } label: {
                        Text(verbatim: event.quote).lineLimit(2).multilineTextAlignment(.leading)
                    }.buttonStyle(.link)
                }
            }
        }
    }
}

struct CandidateReview: View {
    let current: AttributionPage.Account
    let page: AttributionPage
    let show: (AttributionPage.Evidence) -> Void
    let choose: (AttributionPage.Account) -> Void
    let separate: (String) -> Void
    var body: some View {
        ForEach(page.suggestions) { hint in
            if let id = hint.partner(current.id), let partner = page.people.first(where: { $0.id == id }) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(AttributionText.value("可能是同一个人")).font(.headline)
                    Text(verbatim: partner.display).fontWeight(.medium)
                    Text(hint.explanation + "  ·  " + hint.shared.joined(separator: " · "))
                        .foregroundStyle(.secondary).font(.callout)
                    ForEach(hint.evidence) { event in
                        Button { show(event) } label: {
                            HStack(alignment: .firstTextBaseline) {
                                Text(AttributionText.sourceName(event.name)).fontWeight(.medium)
                                Text(verbatim: event.quote).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.caption)
                            }
                        }.buttonStyle(.plain)
                    }
                    HStack {
                        Button(AttributionText.value("不是同一个人")) { separate(partner.id) }
                        Spacer()
                        Button(AttributionText.value("核对并归并")) { choose(partner) }
                    }.controlSize(.small)
                }.padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct ContactConversation: View {
    let source, label, stamp: String
    @Environment(\.dismiss) private var dismiss
    @State private var events: [AttributionPage.Evidence]?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(AttributionText.sourceName(label)).font(.headline)
                Spacer()
                Button(AttributionText.value("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let events, !events.isEmpty {
                ScrollView {
                    ForEach(events) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                if item.excerpt == true { Text(AttributionText.value("片段")) }
                                Text(item.me == true ? AttributionText.value("我") : (item.alias ?? ""))
                                Text(Date(timeIntervalSince1970: item.at), format: .dateTime.year().month().day().hour().minute())
                            }.font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: item.quote).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(10).background(item.source == source ? Color.accentColor.opacity(0.1) : Color.clear,
                                                 in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            } else if events == nil { ProgressView() }
            else { Text(AttributionText.value("资料已变化或暂时不可用，请重新读取。")) }
        }.padding(20).frame(width: 570, height: 460, alignment: .topLeading)
        .task {
            do {
                let reply = try await StoryWorker.call("person_original", id: source)
                guard reply.status == "ready", reply.stamp == stamp, let list = reply.conversation,
                      list.contains(where: { $0.source == source }) else {
                    events = []
                    return
                }
                events = list
            } catch { events = [] }
        }
    }
}

struct FeishuIdentityImport: View {
    let imported: Bool
    let submit: (String, String?) -> Void
    @State private var importing = false
    @State private var showingFormat = false
    @State private var removing = false
    @State private var problem = false

    var body: some View {
        Menu(AttributionText.value("飞书私聊")) {
            Button(imported ? AttributionText.value("替换本机导入…") : AttributionText.value("导入到本机…")) {
                showingFormat = true
            }
            if imported {
                Button(AttributionText.value("移除本机导入…"), role: .destructive) { removing = true }
            }
        }.fixedSize()
        .sheet(isPresented: $showingFormat) {
            VStack(alignment: .leading, spacing: 14) {
                Text(AttributionText.value("飞书私聊")).font(.headline)
                Text(AttributionText.value("日程和任务不含私聊身份。请选择有权使用的 JSON，包含双方的用户标识、称呼和文本消息。"))
                Text(AttributionText.value("仅保留最近的私聊片段供本机画像核对。新导入将替换上一次导入，可单独移除。"))
                    .foregroundStyle(.secondary)
                if let url = AttributionText.resource.url(forResource: "FeishuExample", withExtension: "json"),
                   let sample = try? String(contentsOf: url, encoding: .utf8) {
                    ScrollView { Text(verbatim: sample).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                }
                HStack {
                    Button(AttributionText.value("取消")) { showingFormat = false }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(AttributionText.value("选择 JSON 文件…")) { importing = true }
                }
            }.padding(20).frame(width: 590, height: 480)
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
                do {
                    let url = try result.get()
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isRegularFile == true, info.isSymbolicLink != true,
                          let bytes = info.fileSize, bytes <= 8 * 1024 * 1024 else { throw AttributionIssue.invalid }
                    let text = try String(contentsOf: url, encoding: .utf8)
                    showingFormat = false
                    submit("importFeishu", text)
                } catch { problem = true }
            }
            .alert(AttributionText.value("请选择不超过 8 MB 的有效 JSON 文件。"), isPresented: $problem) {}
        }
        .alert(AttributionText.value("移除导入的飞书私聊片段？"), isPresented: $removing) {
            Button(AttributionText.value("取消"), role: .cancel) {}
            Button(AttributionText.value("移除"), role: .destructive) { submit("removeFeishu", nil) }
        }
    }
}

extension View {
    /// External authorizations and local imports can change independently of the story stamp.
    func watchPersonSources(_ revision: String?, stamp: String?, changed: @escaping @MainActor () -> Void) -> some View {
        task(id: revision) {
            guard let revision else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                let reply = try? await StoryWorker.call("person_state")
                guard !Task.isCancelled else { return }
                if reply?.personRevision != revision || reply?.stamp != stamp {
                    changed()
                    return
                }
            }
        }
    }
}
