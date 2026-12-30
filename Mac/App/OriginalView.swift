import SwiftUI
import AppKit
import AVKit
import UniformTypeIdentifiers

/// Keep large captures out of a single eager Text layout. Partition on whole
/// characters, with the first search hit close to the top of its own visible block.
struct OriginalPassage: Identifiable {
    let id: Int
    let text: Substring
    let focused: Bool

    static func blocks(_ text: String, query: String) async throws -> [Self] {
        var hit = query.isEmpty ? nil : text.range(of: query, options: .caseInsensitive)
        if hit == nil {
            for word in OriginalText.components(query) {
                try Task.checkCancellation()
                hit = text.range(of: word, options: .caseInsensitive)
                if hit != nil { break }
            }
        }
        var result = [Self]()
        var start = text.startIndex
        while start < text.endIndex {
            try Task.checkCancellation()
            var end = text.index(start, offsetBy: 2400, limitedBy: text.endIndex) ?? text.endIndex
            if end < text.endIndex {
                let half = text.index(start, offsetBy: 1200)
                if let newline = text[half..<end].lastIndex(where: \.isNewline) {
                    end = text.index(after: newline)
                }
            }
            var focused = false
            if let hit, (start..<end).contains(hit.lowerBound) {
                let before = text.index(hit.lowerBound, offsetBy: -80, limitedBy: start) ?? start
                if before > start {
                    end = before
                } else {
                    end = max(end, hit.upperBound)
                    focused = true
                }
            }
            result.append(Self(id: result.count, text: text[start..<end], focused: focused))
            start = end
        }
        return result
    }

    static func marked(_ text: String, query: String) -> AttributedString {
        var value = AttributedString(text)
        guard !query.isEmpty else { return value }
        let parts = value.range(of: query, options: .caseInsensitive) == nil ? OriginalText.components(query) : [query]
        for part in parts {
            guard let match = value.range(of: part, options: .caseInsensitive) else { continue }
            value[match].backgroundColor = Color.iris.opacity(0.14)
            value[match].foregroundColor = Color.ink
        }
        return value
    }
}

@MainActor
struct OriginalView: View {
    @ObservedObject var m: PersonModel
    private let initial: Event
    init(m: PersonModel, e: Event) { self.m = m; self.initial = e }
    private var e: Event {
        guard let current = m.detail, current.id == initial.id else { return initial }
        return current
    }
    @Environment(\.dismiss) private var dismiss
    @State private var cloudDraft: CloudDraft?
    @State private var appleDraft: CloudDraft?
    @State private var feedback = ""
    @State private var error = ""
    @State private var blocks = [OriginalPassage]()

    private var query: String {
        // Model.open has checked the capture ID and version, even when opening
        // from the search panel after the query itself has been dismissed.
        e.searchMatch?.focus ?? (m.page == .timeline && m.showingSearch ? m.searchTerm : "")
    }

    private var raw: URL? {
        guard let url = e.url, FileManager.default.isReadableFile(atPath: url.path) else { return nil }
        return url
    }
    private var title: String { e.title.isEmpty ? e.kind.rawValue : e.title }
    private var stamp: String {
        guard e.dated else { return String(localized: "时间待定") }
        return (e.timeSource.isEmpty ? "" : e.displayTimeSource + "  ") +
            e.date.formatted(.dateTime.year().month(.wide).day().hour().minute())
    }
    private var webURL: URL? {
        guard let c = e.capture, let url = URL(string: c.url),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
        return url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading.padding(.bottom, 18)
            Rule()
            if let capture = e.capture, let article = WebArticle.read(capture) {
                if !capture.note.isEmpty || !capture.tags.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) { details(capture) }
                    }.frame(maxHeight: 104).padding(.top, 8)
                } else { details(capture).padding(.top, 12) }
                ArticleContent(capture: capture, info: article, file: raw, query: query)
                    .id(capture.id + String(capture.itemVersion ?? 0))
            } else if let capture = e.capture {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            VStack(alignment: .leading, spacing: 18) {
                                if !e.path.isEmpty { preview(height: 245) }
                                details(capture)
                            }.padding(.bottom, 18)
                            ForEach(blocks) { block in
                                Text(OriginalPassage.marked(String(block.text), query: block.focused ? query : ""))
                                    .font(.posBody).textSelection(.enabled).lineSpacing(7)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .topLeading)
                                    .id(block.id)
                            }
                        }.padding(.vertical, 22).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .task(id: capture.itemVersion) {
                        blocks = []
                        let term = query
                        guard let next = try? await OriginalPassage.blocks(capture.text, query: term),
                              !Task.isCancelled else { return }
                        blocks = next
                        if let focus = next.first(where: { $0.focused }), !capture.note.localizedCaseInsensitiveContains(term) {
                            await Task.yield()
                            if !Task.isCancelled { scroll.scrollTo(focus.id, anchor: .top) }
                        }
                    }
                }.frame(maxHeight: .infinity)
            }
            Rule()
            actions.padding(.top, 16)
        }
        .padding(.horizontal, 28).padding(.vertical, 22).frame(width: 808, height: 572)
        .foregroundStyle(Color.ink).background(Color.white).buttonStyle(.plain).tint(Color.iris)
        .alert(String(localized: "未能完成操作"), isPresented: Binding(get: { !error.isEmpty }, set: { if !$0 { error = "" } })) {
            Button(String(localized: "好")) { error = "" }
        } message: { Text(error) }
        .sheet(item: $cloudDraft) { draft in
            PersonCloudView(cloud: m.hosted, draft: draft).frame(width: 640, height: 620)
        }
        .sheet(item: $appleDraft) { draft in
            PersonAppleSyncView(sync: m.appleSync, draft: draft).frame(width: 640, height: 620)
        }
        .onExitCommand { if error.isEmpty { dismiss() } }
        .task(id: feedback) {
            guard !feedback.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { feedback = "" }
        }
    }

    private var heading: some View {
        HStack(spacing: 14) {
            POIcon(icon: e.kind.icon, fill: e.kind.fill, size: 47)
            VStack(alignment: .leading, spacing: 6) {
                Text(e.displayTitle).font(.posSection).lineLimit(e.kind == .web ? 2 : 1).textSelection(.enabled)
                HStack(spacing: 11) {
                    Text(e.displaySource).lineLimit(1)
                    Text("·")
                    Text(stamp)
                }.font(.posMeta).foregroundStyle(Color.muted)
            }
            Spacer()
            POSIconButton(symbol: "xmark", label: String(localized: "关闭  Esc")) { dismiss() }
        }
    }

    @ViewBuilder private func preview(height: CGFloat) -> some View {
        if let file = raw {
            if e.isMovie || e.kind == .audio ||
                UTType(filenameExtension: (e.path as NSString).pathExtension)?.conforms(to: .audio) == true {
                OriginalPlayer(url: file, mime: e.capture?.mimeType, start: e.mediaMatch?.seconds)
                    .id(file).frame(height: e.kind == .audio ? 116 : height)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                if e.kind == .audio {
                    if let match = e.mediaMatch {
                        Text(match.heading).font(.posMeta).monospacedDigit().foregroundStyle(Color.muted)
                        Text(OriginalPassage.marked(match.excerpt, query: query)).font(.posBody).textSelection(.enabled)
                    }
                    MediaEvidenceControls(model: m, event: e)
                }
            } else if e.isImage {
                Button {
                    var attachment = e
                    attachment.viewingAttachment = true
                    m.detail = attachment
                } label: {
                    PreviewImage(event: e, size: 2048, fit: true)
                        .frame(maxWidth: .infinity).frame(height: height)
                        .background(Color.soft, in: RoundedRectangle(cornerRadius: 14))
                        .clipShape(RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
                }.help(String(localized: "打开原图"))
            } else {
                HStack(spacing: 15) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.path)).resizable().frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(e.kind == .file ? e.displayTitle : e.path).font(.posControl).lineLimit(1).truncationMode(.middle)
                        if let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                            Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)).foregroundStyle(Color.muted)
                        }
                    }
                    Spacer()
                    Button(String(localized: "导出文件…")) { exportOriginal(e, model: m) }.foregroundStyle(Color.iris)
                }.padding(16).background(Color.soft, in: RoundedRectangle(cornerRadius: 14))
            }
        } else {
            Label(String(localized: "找不到本机文件，请检查原件是否已移动。"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Color.muted).frame(maxWidth: .infinity).padding(22)
        }
    }

    @ViewBuilder private func details(_ c: Capture) -> some View {
        if !c.url.isEmpty {
            HStack(spacing: 12) {
                Image(systemName: "link")
                if let timestamp = e.momentLink {
                    Button { open(timestamp) } label: { Label(String(localized: "跳到视频时间点"), systemImage:"play.circle") }
                } else if let webURL {
                    Button { open(webURL) } label: {
                        Text(c.url).lineLimit(1).truncationMode(.middle)
                    }.help(String(localized: "在浏览器中打开原网页"))
                } else { Text(c.url).lineLimit(2).textSelection(.enabled) }
                Spacer()
                Button { copy(c.url, String(localized: "链接已复制")) } label: { Image(systemName: "doc.on.doc") }.help(String(localized: "复制链接"))
            }.foregroundStyle(Color.iris).font(.posBody)
        }
        if !c.note.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label(String(localized: "我的备注"), systemImage: "square.and.pencil").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.iris)
                Text(OriginalPassage.marked(c.note, query: query)).font(.posBody).lineSpacing(6).textSelection(.enabled)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.lavender, in: RoundedRectangle(cornerRadius: 14))
        }
        if !c.tags.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(c.tags, id: \.self) { tag in
                        Button("#" + tag) {
                            m.quickFind()
                            m.category = .all
                            m.query = "#" + tag
                        }.buttonStyle(.plain).foregroundStyle(Color.iris)
                    }
                }
            }.scrollIndicators(.hidden)
        }
        if !c.text.isEmpty {
            if e.kind == .web, WebArticle.read(c) == nil {
                Text(String(localized: "剪藏原文")).font(.posReading).foregroundStyle(Color.muted)
            }
        } else if e.path.isEmpty && c.note.isEmpty && c.url.isEmpty {
            Text(String(localized: "这条原件没有文字内容。")).foregroundStyle(Color.muted)
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if e.dated {
                Button { goToDay() } label: { Label(String(localized: "查看当天"), systemImage: "calendar") }.buttonStyle(POSChoice())
            }
            if let capture = e.capture, !capture.text.isEmpty, m.hosted.signedIn || m.appleSync.enabled {
                Menu {
                    if m.hosted.signedIn {
                        Button(String(localized: "保存到 自建资料库…")) {
                            cloudDraft = CloudDraft(title: title, text: capture.text, source: e.source)
                        }
                    }
                    if m.appleSync.enabled {
                        Button(String(localized: "加入 iCloud 同步…")) {
                            appleDraft = CloudDraft(title: title, text: capture.text, source: e.source)
                        }
                    }
                } label: { Image(systemName: "icloud.and.arrow.up").frame(width: 24, height: 24) }
                .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain)
                .help(String(localized: "保存文字到云空间")).accessibilityLabel(String(localized: "保存文字到云空间"))
                POSIconButton(symbol: "doc.on.doc", label: String(localized: "复制原文")) { copy(capture.text, String(localized: "原文已复制")) }
            }
            if raw != nil {
                POSIconButton(symbol: "square.and.arrow.up", label: String(localized: "导出文件")) { exportOriginal(e, model: m) }
            }
            if !feedback.isEmpty { Text(feedback).font(.posMeta).foregroundStyle(Color.iris) }
            Spacer()
            RecordActions(m: m, event: e)
        }
    }

    private func goToDay() {
        m.route(.timeline)
        m.category = .all
        m.endSearch()
        m.choose(e.date)
    }
    private func open(_ url: URL) {
        if !NSWorkspace.shared.open(url) { error = String(localized: "无法打开，请检查文件或链接。") }
    }
    private func copy(_ text: String, _ message: String) {
        let board = NSPasteboard.general
        board.clearContents()
        if board.setString(text, forType: .string) { feedback = message }
        else { error = String(localized: "无法写入剪贴板。") }
    }
}

private struct OriginalPlayer: View {
    let url: URL
    let mime: String?
    let start: Double?
    @State private var player: AVPlayer?
    @State private var failed = false
    var body: some View {
        ZStack {
            Color.black
            if failed { Text(String(localized: "这台 Mac 无法播放此文件。")).foregroundStyle(Color.white) }
            else if let player { VideoPlayer(player: player) }
            else { ProgressView() }
        }
        .task(id: url) {
            let asset = playbackAsset(url, mime: mime)
            let canPlay = try? await asset.load(.isPlayable)
            guard !Task.isCancelled else { return }
            guard canPlay == true else { failed = true; return }
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            if let start, let duration = try? await asset.load(.duration).seconds,
               start >= 0, start < duration {
                await p.seek(to: CMTime(seconds: start, preferredTimescale: 1000),
                             toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard !Task.isCancelled else { return }
            player = p
        }
        .onDisappear { player?.pause(); player = nil }
    }
}
