import SwiftUI

/// A single image surface, regardless of whether the capture has a motion resource.
struct MediaTile: View {
    let event: Event
    var edge: CGFloat = 13
    let m: PersonModel
    var showsActions = true
    private var accessibilityTitle: String {
        let type = event.live.isEmpty ? event.kind.title : String(localized: "实况照片")
        return type + " " + event.clock + " " + (event.searchExcerpt ?? "")
    }
    @State private var hovering = false

    var body: some View {
        Button { m.open(event.id) } label: {
            GeometryReader { geo in
                let frame = geo.size
                ZStack {
                    Color.soft
                    PreviewImage(event: event, size: 512, fillEdge: max(frame.width, frame.height))
                        .frame(width: frame.width, height: frame.height)
                        .clipped()
                }
                .frame(width: frame.width, height: frame.height)
                .overlay(alignment: .topLeading) {
                    if !event.live.isEmpty {
                        Image(systemName: "livephoto").font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white).shadow(color: .black.opacity(0.6), radius: 2)
                            .padding(10)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let match = event.mediaMatch {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(match.heading).font(.posMeta).monospacedDigit()
                            Text(match.excerpt).font(.posControl).lineLimit(2)
                        }
                        .foregroundStyle(.white).padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(LinearGradient(colors: [.clear, .black.opacity(0.72)],
                                                   startPoint: .top, endPoint: .center))
                    } else if event.isMovie {
                        LinearGradient(
                            colors: [.clear, .black.opacity(0.42)], startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 46).allowsHitTesting(false)
                        HStack(spacing: 5) {
                            Image(systemName: "play.fill").font(.system(size: 10))
                            if let duration = event.videoTime {
                                Text(duration).font(.system(size: 12, weight: .medium)).monospacedDigit()
                            }
                        }.foregroundStyle(.white).shadow(radius: 1.5).padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: edge, style: .continuous))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .overlay(alignment: .topTrailing) {
            if showsActions {
                RecordActions(m: m, event: event, onImage: true)
                    .opacity(hovering ? 1 : 0).padding(6)
            }
        }.onHover { hovering = $0 }
    }
}

struct RecordImage: View {
    let m: PersonModel
    let event: Event
    var body: some View {
        Button { m.open(event.id, attachment: true) } label: {
            PreviewImage(event: event, size: 512, fillEdge: 116)
                .frame(width: 116, height: 88).clipped()
                .clipShape(RoundedRectangle(cornerRadius: POS.posRadiusControl, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(POSNavigationButton()).accessibilityLabel(String(localized: "查看图片"))
    }
}
