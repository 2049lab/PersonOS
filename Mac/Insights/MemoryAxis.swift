import SwiftUI

/// The same time window drives every memory page. Zoom about the point between the user's fingers.
struct MemoryAxis: View {
    @Binding var lens: MemoryLens
    @ObservedObject var model: TimeStories
    let entries: [MemoryEntry]
    let historical: Bool
    let selected: UUID?
    let select: (MemoryEntry) -> Void
    let open: (String) -> Void
    @State private var reply: StoryReply?
    @State private var loaded = ""
    @State private var chosen: ContextSpan?
    @GestureState private var magnification: CGFloat = 1
    @GestureState private var pivot: UnitPoint = .center
    private var key: String { (model.stamp ?? "") + lens.key }

    var body: some View {
        let fresh = !historical && loaded == key && model.stamp != nil
        let map = ContextMap(lens: lens, entries: entries, selected: selected,
                             spans: fresh ? reply?.axis ?? [] : [], days: fresh ? reply?.density ?? [] : [])
        VStack(spacing: 4) {
            MemoryZoomBar(lens: $lens)
            GeometryReader { proxy in
                let width = max(1, proxy.size.width)
                let marks = place(map, width: width)
                ZStack(alignment: .topLeading) {
                    grid(map, width: width, marks: marks)
                        .contentShape(Rectangle())
                        .onTapGesture { point in zoom(map, fraction: point.x / width, inward: true) }
                    if lens.scale != .day {
                        ticks(map, width: width)
                            .frame(width: width, height: 30).offset(y: 63)
                    }
                    ForEach(marks) { mark in
                        chip(mark, active: mark.id == map.focus)
                    }
                }.scaleEffect(x: min(1.6, max(0.6, magnification)), y: 1, anchor: pivot)
                    .frame(width: width, height: 93).clipped().contentShape(Rectangle())
                    .simultaneousGesture(MagnifyGesture(minimumScaleDelta: 0.05)
                        .updating($magnification) { event, scale, _ in scale = event.magnification }
                        .updating($pivot) { event, point, _ in point = event.startAnchor }
                        .onEnded { event in
                            guard abs(event.magnification - 1) > 0.09 else { return }
                            zoom(map, fraction: event.startAnchor.x, inward: event.magnification > 1)
                        })
                    .simultaneousGesture(DragGesture(minimumDistance: 22).onEnded { gesture in
                        let dx = gesture.translation.width
                        if abs(dx) > max(52, abs(gesture.translation.height) * 1.6) { lens.move(dx < 0 ? 1 : -1) }
                    })
            }.frame(height: 93)
        }
        .padding(.horizontal, POS.posSpace16).padding(.vertical, POS.posSpace8)
        .background(.white, in: RoundedRectangle(cornerRadius: POS.posRadiusCard))
        .task(id: key) {
            let token = key
            guard let stamp = model.stamp else { reply = nil; return }
            do {
                try await Task.sleep(for: .milliseconds(110))
                let value = try await StoryWorker.call("axis", interval: lens.interval)
                guard !Task.isCancelled, key == token else { return }
                guard value.status == "ready", value.stamp == stamp else { model.refresh(); return }
                reply = value
                loaded = token
            } catch { if !Task.isCancelled { reply = nil } }
        }
        .onChange(of: key) { chosen = nil }
        .sheet(item: $chosen) { span in
            if let stamp = model.stamp, loaded == key {
                let trail = MemoryTrail(id: span.id, kind: span.kind)
                VStack {
                    HStack {
                        Text("按记录时间回看").font(.posMeta).foregroundStyle(Color.muted)
                        Spacer()
                        Button("完成") { chosen = nil }.keyboardShortcut(.cancelAction)
                    }
                    StoryTimeline(entry: .init(id: span.id, title: span.title, names: lens.title, at: span.end,
                                               amount: 0, kind: span.kind), mode: trail.mode, stamp: stamp,
                                  open: { chosen = nil; open($0) }, invalidated: { chosen = nil; model.refresh() },
                                  lens: lens, formal: model.stats["formal"] == 1)
                }.padding(24).frame(width: 720, height: 560)
            }
        }
    }

    /// Native button hit regions cover the date ticks even in windows that intercept background taps.
    private func ticks(_ map: ContextMap, width: CGFloat) -> some View {
        let periods = map.subperiods(for: lens.scale)
        return HStack(spacing: 0) {
            ForEach(periods, id: \.start) { period in
                let midpoint = period.start.addingTimeInterval(period.duration / 2)
                let fraction = midpoint.timeIntervalSince(map.interval.start) / map.interval.duration
                let next = map.zoom(lens, at: fraction, inward: true)
                Button { zoom(map, fraction: fraction, inward: true) } label: {
                    Color.clear.frame(width: width * period.duration / map.interval.duration)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("放大到" + next.title).help(next.title)
            }
        }
    }

    private func zoom(_ map: ContextMap, fraction: Double, inward: Bool) {
        withAnimation(.easeInOut(duration: 0.2)) { lens = map.zoom(lens, at: fraction, inward: inward) }
    }

    private struct Placed: Identifiable {
        let mark: ContextMap.Mark
        let rect: CGRect
        var id: String { mark.id }
        var color: Color {
            switch mark.group {
            case .story: .iris
            case .activity: .teal
            case .goal: .orange
            }
        }
    }

    private func place(_ map: ContextMap, width: CGFloat) -> [Placed] {
        let range = map.interval
        func x(_ date: Date) -> CGFloat {
            max(0, min(width, width * date.timeIntervalSince(range.start) / range.duration))
        }
        func rank(_ mark: ContextMap.Mark) -> Int {
            if mark.id == map.focus { return 0 }
            if map.related.contains(mark.id) { return 1 }
            if mark.owner?.latest.horizon?.scale == lens.scale { return 2 }
            return 3
        }
        var placed = [Placed]()
        var occupied = [[CGRect]](repeating: [], count: 3)
        let sorted = map.marks.sorted { left, right in
            if rank(left) != rank(right) { return rank(left) < rank(right) }
            return left.end == right.end ? left.start < right.start : left.end > right.end
        }
        for mark in sorted {
            let whole = mark.owner?.latest.horizon?.scale == .all
            let start = whole ? 0 : x(mark.start)
            let finish = whole ? width : x(mark.end)
            let size = min(width, max(9, finish - start))
            let origin = max(0, min(width - size, start - (size - finish + start) / 2))
            // Long plans share two lanes. Keep one available for actual events at the focal scale.
            let available = mark.duration && mark.id != map.focus && lens.scale != .all ? [0, 2] : [0, 1, 2]
            let lanes = [mark.group.rawValue] + available.filter { $0 != mark.group.rawValue }
            for lane in lanes {
                let frame = CGRect(x: origin, y: Double(lane) * 20 + 1, width: size, height: 17)
                if occupied[lane].contains(where: { $0.intersects(frame.insetBy(dx: -2, dy: 0)) }) { continue }
                occupied[lane].append(frame)
                placed.append(Placed(mark: mark, rect: frame))
                break
            }
        }
        return placed
    }

    private func chip(_ placed: Placed, active: Bool) -> some View {
        let rect = placed.rect, item = placed.mark
        return Button {
            if let owner = item.owner { select(owner) } else { chosen = item.story }
        } label: {
            ZStack(alignment: .leading) {
                if item.duration {
                    RoundedRectangle(cornerRadius: 5).fill(placed.color.opacity(active ? 0.32 : 0.13))
                } else {
                    observations(placed)
                }
                if rect.width > 38 {
                    Text(verbatim: item.name).font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.ink).lineLimit(1).padding(.horizontal, 7)
                }
                if item.duration { Capsule().fill(placed.color).frame(width: 3, height: 11).padding(.leading, 2) }
            }.frame(width: rect.width, height: rect.height)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(active ? placed.color : .clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(item.label).accessibilityLabel(item.label)
            .offset(x: rect.minX, y: rect.minY)
    }

    private func observations(_ placed: Placed) -> some View {
        Canvas { context, size in
            let item = placed.mark, lineY = size.height - 2
            var line = Path()
            line.move(to: CGPoint(x: 3, y: lineY))
            line.addLine(to: CGPoint(x: size.width - 3, y: lineY))
            context.stroke(line, with: .color(placed.color.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            let values = item.observations.isEmpty ? [item.start, item.end] : item.observations
            let span = max(1, item.end.timeIntervalSince(item.start))
            for day in values {
                let x = day.timeIntervalSince(item.start) / span * (size.width - 6)
                let y = size.width < 36 ? size.height / 2 - 3 : lineY - 4
                context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 6, height: 6)), with: .color(placed.color))
            }
        }
    }

    private func grid(_ map: ContextMap, width: CGFloat, marks: [Placed]) -> some View {
        let scale = lens.scale
        return Canvas { context, size in
            var bins = [Int: Int]()
            for day in map.days {
                let x = width * (day.at - map.interval.start.timeIntervalSince1970) / map.interval.duration
                bins[Int(x / 4), default: 0] += day.count
            }
            let top = log1p(Double(bins.values.max() ?? 1))
            for (index, count) in bins {
                let height = 1 + 9 * log1p(Double(count)) / top
                context.fill(Path(CGRect(x: Double(index * 4), y: 73 - height, width: 3, height: height)),
                             with: .color(Color.iris.opacity(0.42)))
            }
            let steps = scale == .week ? 7 : 6
            let formatter = DateFormatter()
            formatter.calendar = MemoryLens.calendar
            formatter.dateFormat = scale == .day || map.interval.duration <= 86400 ? "HH:mm" : map.interval.duration > 31536000 ? "yy/MM" : "M月d日"
            for i in 0..<steps {
                let fraction = Double(i) / Double(steps)
                let x = width * fraction
                context.fill(Path(CGRect(x: x, y: 0, width: 1, height: 74)), with: .color(Color.line))
                let text = Text(formatter.string(from: map.date(at: fraction))).font(.system(size: 10))
                    .foregroundColor(Color.muted)
                context.draw(text, at: CGPoint(x: x + 2, y: 78), anchor: .topLeading)
            }
            for child in marks {
                for parent in marks where child.mark.parents.contains(parent.id) {
                    let a = CGPoint(x: child.rect.midX, y: child.rect.midY)
                    let b = CGPoint(x: parent.rect.midX, y: parent.rect.midY)
                    var line = Path()
                    line.move(to: a)
                    line.addCurve(to: b, control1: CGPoint(x: a.x, y: b.y), control2: CGPoint(x: b.x, y: a.y))
                    context.stroke(line, with: .color(child.color.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
        }
        .accessibilityLabel("时间轴，双指缩放，横向拖动翻期")
    }
}
