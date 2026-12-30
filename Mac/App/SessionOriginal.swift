import SwiftUI

/// Read only the selected source. The local index never stores the conversation body.
actor SessionReader {
    let entry: LocalSession
    init(_ entry: LocalSession) { self.entry = entry }

    func conversation() throws -> [SessionTurn] {
        let file = entry.file
        guard file.resolvingSymlinksInPath().path == file.path, let current = AgentFile(file) else {
            throw LocalFailure("来源文件已移动或不可用")
        }
        let captures = try current.captures(from: entry.agent, selecting: entry.id, preview: true)
        guard let turns = captures.first(where: { $0.id == entry.key })?.turns else {
            throw LocalFailure("未找到可显示的对话正文。")
        }
        var budget = 8 << 20
        return try turns.map { message in
            try Task.checkCancellation()
            var turn = message
            turn.images = message.images?.compactMap { url -> String? in
                guard !url.isEmpty, budget > 0, let image = autoreleasepool(invoking: { SessionImage.thumbnail(url) }),
                      image.utf8.count <= budget else { return nil }
                budget -= image.utf8.count
                return image
            }
            return turn
        }
    }

    // A captured item can also have a live, authorized read-only source. Only
    // supplement a message if its position, speaker, time, text and image count all match.
    func supplement(_ saved: [SessionTurn]) throws -> [SessionTurn] {
        let live = try conversation()
        var result = saved
        for (i, old) in saved.enumerated() where old.imageCount != nil && i < live.count {
            let new = live[i]
            if old.role == new.role, old.text == new.text, old.imageCount == new.imageCount,
               let time = old.at, let other = new.at, abs(time - other) < 0.001 {
                result[i].images = new.images
            }
        }
        return result
    }
}

extension LocalStore {
    func dialogue(_ id: String) throws -> [SessionTurn] {
        try archive().dialogue(id)
    }
}

struct SessionOriginal: View {
    @ObservedObject var m: PersonModel
    let event: Event
    @Environment(\.dismiss) private var dismiss
    @State private var turns: [SessionTurn]?
    @State private var evidence = [ChatEvidence]()
    @State private var issue = ""
    @State private var attempt = 0
    @State private var preview: SaveSessionPreview?
    @State private var confirming = false
    @State private var saving = false

    private var current: Event {
        guard let detail = m.detail, detail.id == event.id else { return event }
        return detail
    }
    private var stamp: String {
        guard event.dated else { return event.source }
        let date = event.date.formatted(.dateTime.locale(Locale(identifier: "zh_CN")).year().month().day().hour().minute())
        return event.source + "  ·  " + date
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: POS.posSpace12) {
                if let agent = event.session?.agent ?? LocalAgent.allCases.first(where: { $0.name == event.source }) {
                    Connector.agent(agent).icon(size: POS.posSpace36)
                } else if event.source == "ChatGPT" {
                    AppIcon(logo: AppIcon.image(at: "AgentIcons/chatgpt.png"), symbol: Category.session.icon, size: POS.posSpace36)
                } else {
                    POIcon(icon: Category.session.icon, fill: POS.posSurfaceWash, size: POS.posSpace36)
                }
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    Text(current.title).font(.posSection).lineLimit(1).textSelection(.enabled)
                    Text(stamp).font(.posMeta).foregroundStyle(Color.muted).lineLimit(1)
                }
                Spacer(minLength: POS.posSpace8)
                if event.capture != nil {
                    if event.dated {
                        POSIconButton(symbol: "calendar", label: "查看当天") {
                            m.route(.timeline)
                            m.category = .all
                            m.endSearch()
                            m.choose(event.date)
                        }
                    }
                    RecordActions(m: m, event: current)
                } else if let entry = event.session, preview != nil, turns != nil, issue.isEmpty,
                          m.canSavePreview(entry) {
                    Button(saving ? "正在保存…" : "仅保存这条") { confirming = true }
                        .buttonStyle(POSChoice()).disabled(saving)
                        .help("将当前对话保存到本机原件库，不开启持续同步。")
                }
                POSIconButton(symbol: "xmark", label: "关闭  Esc") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, POS.posSpace24).padding(.vertical, POS.posSpace16)
            if let capture = current.capture, !capture.note.isEmpty || !capture.tags.isEmpty {
                let note = ([capture.note] + capture.tags.map { "#" + $0 }).filter { !$0.isEmpty }.joined(separator: "  ")
                Text(note).font(.posBody).textSelection(.enabled).lineLimit(2).help(note)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, POS.posSpace24).padding(.bottom, POS.posSpace12)
            }
            Rule()
            Group {
                if !issue.isEmpty {
                    VStack(spacing: POS.posSpace12) {
                        Text(issue).foregroundStyle(Color.muted)
                        Button("重新加载") { attempt += 1 }.buttonStyle(POSChoice())
                    }
                } else if let turns {
                    ConversationTranscript(turns: turns, source: event.source,
                                           query: m.showingSearch ? m.searchTerm : "", evidence: evidence) {
                        issue = "暂时无法显示这段对话。"
                    }
                } else {
                    ProgressView().controlSize(.small).accessibilityLabel("正在读取对话")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 808, height: 572).background(Color.white).foregroundStyle(Color.ink)
        .alert("仅保存这条会话？", isPresented: $confirming, presenting: preview) { _ in
            Button("取消", role: .cancel) {}
            Button("仅保存这条") { saving = true }
        } message: { item in
            Text(item.explanation)
        }
        .task(id: saving) {
            guard saving, let preview else { return }
            defer { saving = false }
            do {
                let added = try await preview.save()
                guard !Task.isCancelled, m.canPresent else { return }
                m.reload()
                dismiss()
                m.notify(added ? "已保存这条会话" : "这条会话已在原件库中")
            } catch {
                if !Task.isCancelled && m.canPresent {
                    issue = (error as? LocalFailure)?.message ?? "保存未完成，请重新加载会话。"
                }
            }
        }
        .task(id: attempt) {
            issue = ""
            turns = nil
            preview = nil
            do {
                let messages: [SessionTurn]
                if let entry = event.session {
                    let opened = try await SaveSessionPreview.open(entry) { [weak owner = m] in
                        owner?.canSavePreview(entry) == true
                    }
                    messages = opened.turns
                    preview = opened
                } else {
                    let saved = try await m.local.dialogue(event.id)
                    if m.showsSessions, saved.contains(where: { $0.imageCount != nil }),
                       let entry = m.sessionPreviews.first(where: { $0.id == event.id })?.session,
                       entry.agent == .codex, let enhanced = try? await SessionReader(entry).supplement(saved),
                       m.showsSessions {
                        messages = enhanced
                    } else {
                        messages = saved
                    }
                }
                try Task.checkCancellation()
                guard !messages.isEmpty else { throw LocalFailure("这段对话没有可显示的消息。") }
                evidence = await ChatEvidence.locate(in: messages, query: m.showingSearch ? m.searchTerm : "",
                                                     hit: current.searchMatch, reading: current.readingCitation)
                try Task.checkCancellation()
                turns = messages
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }
}

private extension PersonModel {
    func canSavePreview(_ entry: LocalSession) -> Bool {
        guard canPresent, showsSessions, detail?.capture == nil, detail?.session == entry else { return false }
        let id = entry.key
        return sessionPreviews.contains { $0.id == id && $0.session?.file == entry.file }
    }
}

/// The reading surface accepts no chat commands, including send, edit or delete.
struct ConversationTranscript: View {
    let turns: [SessionTurn]
    let source: String
    var query = ""
    var evidence = [ChatEvidence]()
    let failed: () -> Void
    @State private var selection = 0

    var body: some View {
        let index = min(selection, max(0, evidence.count - 1))
        let cited = evidence.isEmpty ? nil : evidence[index]
        VStack(spacing: 0) {
            if let cited {
                let message = turns[cited.index]
                VStack(alignment: .leading, spacing: POS.posSpace4) {
                    HStack(spacing: POS.posSpace8) {
                        Text(message.role == "user" ? "我" : message.role == "assistant" ? source : "原文")
                            .foregroundStyle(Color.iris)
                        if let time = message.at {
                            Text(Date(timeIntervalSince1970: time), format: .dateTime.year().month().day().hour().minute().second())
                        }
                        Spacer()
                        if evidence.count > 1 {
                            Text("引文 \(index + 1) / \(evidence.count)").monospacedDigit()
                            POSIconButton(symbol: "chevron.up", label: "上一条引文") { selection = index - 1 }
                                .disabled(index == 0)
                            POSIconButton(symbol: "chevron.down", label: "下一条引文") { selection = index + 1 }
                                .disabled(index + 1 == evidence.count)
                        }
                    }.font(.posMeta).foregroundStyle(Color.muted)
                    Text(verbatim: cited.text).font(.posBody).lineLimit(3).textSelection(.enabled).help(cited.text)
                }
                .padding(.horizontal, POS.posSpace24).padding(.vertical, POS.posSpace8)
                .background(Color.lavender)
            }
            let turn = cited?.index
            // Each jump starts the renderer's bounded page at the selected evidence.
            transcript(citedTurn: turn).id(turn)
        }
    }

    private func transcript(citedTurn: Int?) -> some View {
        TranscriptSurface(source: source, query: query, history: {
            turns.enumerated().map { index, message in
                var row: [String: Any] = ["role": message.role, "text": message.caption]
                if citedTurn == index { row["cited"] = true }
                if let count = message.imageCount {
                    row["imageCount"] = count
                    row["images"] = message.images ?? []
                }
                if let time = message.at { row["at"] = time }
                return row
            }
        }, failed: failed)
    }
}
