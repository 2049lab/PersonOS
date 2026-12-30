import SwiftUI

struct ItemReader: View {
    @Environment(PhoneSession.self) private var session
    @EnvironmentObject private var cloud: PersonCloud
    @EnvironmentObject private var appleSync: PersonAppleSync
    @Environment(\.dismiss) private var dismiss
    let row: JournalRow
    let didSend: () -> Void
    @State private var draft: CloudDraft?
    @State private var appleDraft: CloudDraft?
    @State private var editing: HandNote?
    @State private var editingText = ""
    @State private var deleting = false
    @State private var sending = false
    @State private var showOriginal = false
    @State private var sent = false
    @State private var error: String?

    private var current: HandNote? {
        if let id = row.local?.id { return session.notes.first { $0.id == id } }
        guard case .mac(let id) = row.id, row.item.kind == "note", let peer = session.journalPeer else { return nil }
        return session.notes.first { $0.binding?.peer == peer && $0.binding?.remoteID == id }
    }
    private var onMac: Bool { sent || (row.onMac && current == row.local) }

    var body: some View {
        let item = current?.item ?? row.item
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !item.title.isEmpty && !item.text.hasPrefix(item.title) {
                    Text(verbatim: item.title).font(.title2.weight(.medium))
                }
                Text(verbatim: item.source + " · " + row.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.subheadline).foregroundStyle(.secondary)
                if let chat = row.conversation, !showOriginal {
                    JournalTranscript(chat: chat)
                } else if !item.text.isEmpty {
                    Text(verbatim: item.text).lineSpacing(6).textSelection(.enabled)
                }
                ForEach(row.presentation(expanded: true).links) { link in
                    JournalLinkView(link: link)
                }
                if let note = current, let attachment = note.attachment {
                    JournalMedia(note: note, attachment: attachment)
                    if attachment.kind == .image { PhotoDeliveryButton(note: note) }
                }
                if current == nil {
                    Label("Mac 返回的文字可能是节选，完整原件在 Mac 上。", systemImage: "macbook")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let note = current, let link = note.binding, link.peer == session.journalPeer {
                    if let other = link.conflict {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("两端都修改了这条手记", systemImage: "exclamationmark.triangle").font(.headline)
                            Text("上方是 iPhone 版本，以下是 Mac 版本。选择后两端将保留同一份文字。")
                                .font(.footnote).foregroundStyle(.secondary)
                            Text(verbatim: other).lineSpacing(4).textSelection(.enabled)
                            Button("保留 iPhone 版本") { resolve(note, useMac: false) }
                            Button("保留 Mac 版本") { resolve(note, useMac: true) }
                        }
                        .padding(16).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
                    } else {
                        let label = !link.dirty ? (note.attachment == nil ? "已与 Mac 同步" : "文字已与 Mac 同步")
                            : note.text.isEmpty ? "没有可同步的文字" : note.text.unicodeScalars.count > JournalChange.maxLength
                            ? "文字超过 8,000 字，暂存此 iPhone" : session.journalsPaused ? "同步已暂停" : "等待同步到 Mac"
                        Label(label, systemImage: link.dirty ? "arrow.triangle.2.circlepath" : "checkmark.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else if onMac {
                    Label(current?.attachment == nil ? "已存到 Mac" : "文字已存到 Mac", systemImage: "checkmark.circle").font(.footnote).foregroundStyle(.secondary)
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }
        .id(showOriginal)
        .background(row.conversation != nil && !showOriginal ? Color.phoneCanvas : .clear)
        .navigationTitle(row.conversation == nil ? ItemScope(rawValue: item.kind)?.name ?? "资料" : "对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if row.conversation != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showOriginal ? "对话" : "原文") { showOriginal.toggle() }
                }
            }
            if let note = current {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("编辑手记", systemImage: "pencil") {
                            editingText = note.text
                            editing = note
                        }
                        if !note.text.isEmpty {
                            let save = note.attachment == nil ? "存到 " : "仅将文字存到 "
                            if let mac = session.mac, !onMac, note.binding == nil {
                                Button(save + "\(mac.name)", systemImage: "macbook") { send(note, to: mac) }
                            }
                            if appleSync.enabled {
                                Button(save + "iCloud…", systemImage: "icloud.and.arrow.up") {
                                    appleDraft = CloudDraft(title: note.title, text: note.text, source: "iPhone")
                                }
                            }
                            if cloud.signedIn {
                                Button(save + "自建资料库…", systemImage: "server.rack") {
                                    draft = CloudDraft(title: note.title, text: note.text, source: "iPhone")
                                }
                            }
                        }
                        Button("移到最近删除", systemImage: "trash", role: .destructive) { deleting = true }
                    } label: {
                        if sending { ProgressView() } else { Label("管理手记", systemImage: "ellipsis") }
                    }.disabled(sending)
                }
            }
        }
        .sheet(item: $editing) { note in NoteComposer(draft: $editingText, original: note) }
        .onChange(of: current?.exportID) { _, _ in sent = false }
        .sheet(item: $appleDraft) { PersonAppleSyncView(sync: appleSync, draft: $0) }
        .sheet(item: $draft) { PersonCloudView(cloud: cloud, draft: $0) }
        .confirmationDialog(current?.binding != nil && current?.binding?.peer == session.journalPeer
                            ? "手记会在此 iPhone 和配对的 Mac 上移到「最近删除」，30 天内可恢复。"
                            : "手记仅在此 iPhone 上移到「最近删除」，30 天内可恢复。",
                            isPresented: $deleting, titleVisibility: .visible) {
            Button("移到最近删除", role: .destructive) {
                guard let note = current else { return }
                do { try session.remove(note); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }
    }

    private func resolve(_ note: HandNote, useMac: Bool) {
        do { try session.resolve(note, useMac: useMac) }
        catch { self.error = error.localizedDescription }
    }

    private func send(_ note: HandNote, to mac: LinkedMac) {
        guard note.text.unicodeScalars.count <= 8000 else { error = "Mac 单次最多接收 8,000 字。"; return }
        sending = true
        error = nil
        Task {
            defer { sending = false }
            do {
                try await mac.save(id: note.exportID, text: note.text, created: note.created.timeIntervalSince1970)
                sent = true
                didSend()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct JournalTranscript: View {
    let chat: JournalConversation

    var body: some View {
        LazyVStack(spacing: 9) {
            ForEach(chat.transcript) { line in
                let message = chat.messages[line.id]
                if message.id > 0 {
                    let previous = chat.messages[message.id - 1].sent
                    let newDay = !Calendar.current.isDate(previous, inSameDayAs: message.sent)
                    if newDay || message.sent.timeIntervalSince(previous) >= 600 {
                        Text(message.sent.formatted(date: newDay ? .abbreviated : .omitted, time: .shortened))
                            .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                }
                if let speaker = message.speaker, message.id == 0 || chat.messages[message.id - 1].speaker != speaker
                    || message.sent.timeIntervalSince(chat.messages[message.id - 1].sent) >= 600 {
                    Text(verbatim: speaker).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        .padding(.leading, 5).padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                let attachment = line.attachmentSymbol.map { Text(Image(systemName: $0)) + Text(verbatim: "  " + line.text) }
                (attachment ?? Text(verbatim: message.text))
                    .font(.body).lineSpacing(4).textSelection(.enabled)
                    .padding(.vertical, 10).padding(.horizontal, 14)
                    .background(message.mine ? Color.blue.opacity(0.12) : Color(uiColor: .secondarySystemGroupedBackground),
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityLabel((message.mine ? "我，" : "") + (attachment == nil ? message.text : line.text))
                    .accessibilityValue(message.sent.formatted(date: .abbreviated, time: .shortened))
                    .padding(message.mine ? .leading : .trailing, 40)
                    .frame(maxWidth: .infinity, alignment: message.mine ? .trailing : .leading)
            }
        }
    }
}
