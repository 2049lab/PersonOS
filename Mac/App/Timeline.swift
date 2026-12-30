import AVFoundation
import AppKit
import SwiftUI

private extension Event {
    var thumbnailKey: String {
        let identifier = id + (capture?.blobPath ?? path)
        guard let mediaMatch else { return identifier }
        return identifier + ":" + mediaMatch.sha + ":" + String(mediaMatch.seconds ?? 0)
    }
}

// Video decoding suspends the actor, so bound parallel decoders even during fast scrolling.
private actor ThumbPool {
    static let shared = ThumbPool()
    private var availableDecoders = 2
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private func acquireDecoder() async {
        if availableDecoders > 0 {
            availableDecoders -= 1
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }
    private func releaseDecoder() {
        if waiting.isEmpty { availableDecoders += 1 } else { waiting.removeFirst().resume() }
    }
    private let cache = NSCache<NSString, NSImage>()
    init() {
        cache.totalCostLimit = 38 * 1024 * 1024
        cache.countLimit = 240
    }
    func load(_ e: Event, pixels: Int) async -> NSImage? {
        let k = (String(pixels) + ":" + e.thumbnailKey) as NSString
        if let img = cache.object(forKey: k) { return img }
        guard !Task.isCancelled, let u = e.url else { return nil }
        var result: CGImage?
        if e.isMovie {
            await acquireDecoder()
            defer { releaseDecoder() }
            guard !Task.isCancelled else { return nil }
            if let img = cache.object(forKey: k) { return img }
            let generator = AVAssetImageGenerator(asset: playbackAsset(u, mime: e.capture?.mimeType))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: pixels, height: pixels)
            let time = CMTime(seconds: e.mediaMatch?.seconds ?? 0, preferredTimescale: 600)
            if e.mediaMatch?.seconds != nil {
                generator.requestedTimeToleranceBefore = .zero
                generator.requestedTimeToleranceAfter = .zero
            }
            result = try? await generator.image(at: time).image
        } else if let src = CGImageSourceCreateWithURL(
            u as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        {
            result = CGImageSourceCreateThumbnailAtIndex(
                src, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels, kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary)
        }
        guard let cg = result else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        if pixels <= 512 { cache.setObject(img, forKey: k, cost: cg.bytesPerRow * cg.height) }
        return img
    }
}
struct PreviewImage: View {
    let event: Event
    var size = 180
    var fit = false
    @State private var image: NSImage?
    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Image(systemName: event.kind.icon).foregroundStyle(Color.muted)
            }
        }.task(id: event.thumbnailKey) {
            image = nil
            let img = await ThumbPool.shared.load(event, pixels: size)
            if !Task.isCancelled { image = img }
        }
    }
}
/// The feed is newest first. A timestamp can have several independently actionable nodes.
struct TimelineRow: Identifiable {
    // Rows are nonempty contiguous runs in a single day or search result.
    // Share that immutable page instead of allocating an array per original.
    let items: ArraySlice<Event>
    var first: Event { items[items.startIndex] }
    var id: String { first.id }
    let showsClock: Bool
    var spansAbove = [Category]()
    var spansBelow = [Category]()

    var displayLabel: String {
        let kind = first.kind.rawValue
        if first.kind == .audio { return "录音" }
        if first.session != nil || first.timeSource == "继续会话" {
            return first.source + " · " + first.timeSource
        }
        if items.count > 1 || first.inGallery {
            var parts = [items.count > 1 ? "\(items.count) 张图片" : kind]
            if !first.source.isEmpty, first.source != parts[0] { parts.append(first.source) }
            if first.timeSource.hasPrefix("文件"), first.timeSource != parts.last { parts.append(first.timeSource) }
            return parts.joined(separator: " · ")
        }
        if first.kind == .journal || first.source == kind { return first.source }
        return first.source.isEmpty ? kind : kind + " · " + first.source
    }

    // Search shows the same groups without the feed's duration rails.
    static func grouped(_ events: [Event], columns: Int) -> [TimelineRow] {
        guard !events.isEmpty else { return [] }
        var rows = [TimelineRow]()
        // A burst often has thousands of files of the same type. Consult UTType
        // once per extension, only when an adjacent pair can actually be joined.
        var movieExtensions = [String: Bool]()
        func movie(_ event: Event) -> Bool {
            if event.kind == .video { return true }
            let ext = (event.path as NSString).pathExtension
            if let known = movieExtensions[ext] { return known }
            let isMovie = event.isMovie
            movieExtensions[ext] = isMovie
            return isMovie
        }
        var start = events.startIndex
        var showsClock = true
        for index in events.indices.dropFirst() {
            let previous = events[start], event = events[index]
            let sameMinute = previous.day == event.day && previous.clock == event.clock
            if sameMinute, index - start < columns,
               previous.kind == event.kind, previous.source == event.source,
               previous.timeSource == event.timeSource, event.inGallery, previous.inGallery,
               !movie(event), !movie(previous) {
                continue
            }
            rows.append(TimelineRow(items: events[start..<index], showsClock: showsClock))
            start = index
            showsClock = !sameMinute
        }
        rows.append(TimelineRow(items: events[start...], showsClock: showsClock))
        return rows
    }

    static func rows(_ events: [Event], columns: Int) -> [TimelineRow] {
        var rows = grouped(events, columns: columns)
        // Walk forward in time. Two parallel strokes denote two or more overlapping clips.
        // Keeping only the two latest ends bounds the work even for a dense import.
        var ends = [(time: Date, kind: Category)]()
        var day: String?
        var midnight: Date?
        for index in rows.indices.reversed() {
            let item = rows[index].first
            guard !ends.isEmpty || item.duration != nil else { continue }
            let key = item.day
            if key != day {
                ends.removeAll()
                day = key
                midnight = ordinaryMidnight(for: key)
            }
            let time = midnight.flatMap { start in
                seconds(in: item.stamp).map { start.addingTimeInterval($0) }
            } ?? item.date
            ends.removeAll { $0.time <= time }
            if !ends.isEmpty {
                let types = ends.map(\.kind)
                rows[index].spansBelow = types
                rows[index + 1].spansAbove = types
            }
            if let duration = item.duration, duration > 0 {
                ends.append((time.addingTimeInterval(duration), item.kind))
                if ends.count > 2 {
                    ends.sort { $0.time < $1.time }
                    ends.removeFirst()
                }
            }
        }
        return rows
    }

    // Parse the local date once on ordinary days. Preserve the formatter's policy
    // for skipped or repeated local times and for nonstandard timestamps.
    private static func ordinaryMidnight(for day: String) -> Date? {
        var calendar = Dates.cal
        calendar.timeZone = Dates.sql.timeZone
        guard let start = Dates.sql.date(from: day + "T00:00:00"),
              calendar.dateInterval(of: .day, for: start)?.duration == 86_400 else { return nil }
        return start
    }

    private static func seconds(in stamp: String) -> TimeInterval? {
        let clock = stamp.dropFirst(10).prefix(9)
        guard clock.count == 9, clock.first == "T" else { return nil }
        let parts = clock.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isNumber) }),
              let hour = Int(parts[0]), (0..<24).contains(hour),
              let minute = Int(parts[1]), (0..<60).contains(minute),
              let second = Int(parts[2]), (0..<60).contains(second) else { return nil }
        return TimeInterval(hour * 3600 + minute * 60 + second)
    }
}
struct Timeline: View {
    @State private var gridColumns = 3
    private func galleryRow(_ row: TimelineRow) -> some View {
        HStack(spacing: 6) {
            ForEach(row.items) { e in
                MediaTile(event: e, edge: 9, m: m)

            }
            ForEach(row.items.count..<max(gridColumns, row.items.count), id: \.self) { _ in Color.clear }
        }.aspectRatio(CGFloat(gridColumns), contentMode: .fit).padding(.vertical, 3)
    }
    @ViewBuilder private func dayLine(_ row: TimelineRow) -> some View {
        if row.first.inGallery {
            galleryRow(row)
        } else {
            resultCard(row.first).frame(height: 110)
        }
    }

    @ObservedObject var m: PersonModel
    var body: some View {
        VStack(spacing: POS.posSpace12) {
            toolbar
            if m.showingSearch {
                searchPanel
            } else {
                TimelineContextFeed(owner: m, context: m.timelineContext)
            }
        }
        .frame(maxWidth: m.showingSearch ? .infinity : TimelineFeed.maximumWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: Int.self, of: { $0.size.width < 740 ? 2 : $0.size.width > 1390 ? 4 : 3 }) {
            gridColumns = $0
        }
        .onExitCommand {
            if m.showingSearch { m.endSearch() }
            else { m.returnToTimelineList() }
        }
        .background {
            HStack {
                Button("") { m.choose(Dates.shift(m.selected, -1)) }.keyboardShortcut(.leftArrow, modifiers: .command)
                Button("") { m.choose(Dates.shift(m.selected, 1)) }.keyboardShortcut(.rightArrow, modifiers: .command)
            }.disabled(m.showingSearch).hidden()
        }
    }

    private var toolbar: some View {
        let source = m.showingSearch ? nil : m.timelineSource
        return POSPageHeader(source ?? SectionID.timeline.rawValue, actions: {
            if !m.showingSearch, m.timelineSource != nil || m.expandedDay != nil {
                Button { m.returnToTimelineList() } label: {
                    Label(m.timelineSource == nil ? "收起当天" : "返回列表", systemImage: "chevron.left")
                }.buttonStyle(.plain).font(.posControl).foregroundStyle(Color.iris).help("返回列表  Esc")
            }
            JournalBinButton(m: m)
            TagDirectoryButton(m: m)
            if m.showingSearch {
                Button("完成") { m.endSearch() }.buttonStyle(POSChoice())
            } else {
                Button { m.showImport = true } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(POSChoice()).fixedSize().help("导入资料或查看导入记录")
                POSIconButton(symbol: "square.and.pencil", label: "写记录  ⌘ N") { m.compose() }
            }
            WorkspaceSearchSlot().padding(.leading, POS.posSpace8)
        })
    }

    private var searchPanel: some View {
        VStack(spacing: POS.posSpace12) {
            HStack(spacing: POS.posSpace16) {
                Text(m.searchTerm.isEmpty ? "浏览记录" : "搜索结果").font(.posSection)
                Spacer()
                Text("全部日期").font(.posControl).foregroundStyle(POS.posTextMuted)
                TimelineTypePicker(m: m) {}
            }
            if m.finding && m.found.isEmpty {
                ProgressView().controlSize(.small).padding(.top, POS.posSpace48)
            } else {
                results
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(POS.posSpace24).posCanvas()
    }

    private func badge(_ e: Event, _ size: CGFloat) -> some View {
        Group {
            if e.isImage || e.isMovie {
                PreviewImage(event: e).frame(width: size, height: size).clipShape(
                    RoundedRectangle(cornerRadius: 9))
            } else {
                POIcon(icon: e.kind.icon, fill: .white, size: size)
            }
        }
    }
    private func resultCard(_ e: Event) -> some View {
        let excerpt = e.searchExcerpt.flatMap { $0.isEmpty ? nil : $0 } ?? e.subtitle
        let summary = excerpt.isEmpty ? e.kind.rawValue : excerpt.replacingOccurrences(of: "\n", with: " ")
        return Button { m.open(e.id) } label: {
            HStack(spacing: POS.posSpace20) {
                badge(e, e.media ? 64 : 42)
                VStack(alignment: .leading, spacing: 7) {
                    Text(e.source).lineLimit(1)
                    Text(e.clock).monospacedDigit()
                    if let hit = e.searchMatch { Text(hit.label) }
                }.frame(width: 100, alignment: .leading).font(.posMeta).foregroundStyle(Color.hint)
                VStack(alignment: .leading, spacing: 10) {
                    Text(OriginalPassage.marked(e.title, query: m.searchTerm)).font(.posControl).lineLimit(1)
                    Text(OriginalPassage.marked(summary, query: m.searchTerm))
                        .font(.posBody).lineLimit(2).foregroundStyle(Color.hint)
                }
                Spacer()
                Color.clear.frame(width: POS.posSizeBadge)
            }
            .padding(POS.posSpace20).frame(maxWidth: .infinity, alignment: .leading).frame(height: 96)
            .background(e.kind.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .overlay(alignment: .trailing) {
                if e.session == nil { RecordActions(m: m, event: e).padding(.trailing, POS.posSpace16) }
            }
    }
    private var results: some View {
        let rows = m.searchRows(columns: gridColumns)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if rows.isEmpty {
                    blank(m.searchTerm.isEmpty ? "暂无记录" : "没有匹配的原件", icon: "magnifyingglass")
                }
                ForEach(rows) { row in
                    let e = row.first
                    HStack {
                        Button(e.dated ? e.day : "时间待定") {
                            m.endSearch()
                            m.timelineSource = nil
                            m.choose(e.date)
                        }.disabled(!e.dated).foregroundStyle(Color.iris).frame(width: 106)
                        dayLine(row)
                    }
                }
                if m.hasMoreSearch {
                    HStack {
                        Spacer()
                        if m.finding {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("显示更多") { m.lookup(more: true) }.buttonStyle(POSChoice())
                        }
                        Spacer()
                    }.frame(height: POS.posSpace36)
                }
            }.padding(.top, 14)
        }
    }
    private func blank(_ text: String, icon: String = "calendar") -> some View {
        VStack(spacing: 15) {
            Image(systemName: icon).font(.system(size: 26))
            Text(text).font(.posBody)
        }.foregroundStyle(Color.muted).frame(maxWidth: .infinity).padding(.top, 100)
    }
}
