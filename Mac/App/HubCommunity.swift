import SwiftUI

extension EnvironmentValues {
    @Entry var hubRatingFeed = HubRatingFeed.shared
}

/// Star-only ratings contribute to the mean. The discussion shows only short
/// reviews with text. Reading and writing never use a collector's credentials.
struct HubCommunitySection<Details: View>: View {
    let channel: HubRatingChannel
    @ViewBuilder let details: () -> Details
    @Environment(\.hubRatingFeed) private var source
    @ObservedObject private var hub = HubStore.shared
    @State private var feed = Feed.idle
    @State private var refresh = 0

    private enum Feed {
        case idle, loading, unavailable, loaded([HubRating])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            summary
            details()
            Rule()
            HubRatingEditor(channel: channel)
            Rule()
            discussion
        }
        .task(id: refresh) {
            guard refresh > 0 || hub.automaticChecks else { return }
            feed = .loading
            do {
                let values = try await source.ratings(for: channel, refresh: refresh > 0)
                if !Task.isCancelled { feed = .loaded(values) }
            } catch {
                if !Task.isCancelled { feed = .unavailable }
            }
        }
    }

    private var summary: some View {
        let saved = hub.isBookmarked(channel)
        return HStack(spacing: POS.posSpace8) {
            Text(String(localized: "口碑")).font(.posControl.weight(.medium))
            switch feed {
            case .idle:
                Button(String(localized: "从 GitHub 载入评价")) { refresh += 1 }.foregroundStyle(Color.iris)
            case .loading:
                ProgressView().controlSize(.small)
            case .unavailable:
                Text(String(localized: "暂时无法载入评价"))
            case .loaded(let ratings):
                if ratings.isEmpty {
                    Text(String(localized: "暂无评分"))
                } else {
                    let score = Double(ratings.reduce(0) { $0 + $1.stars }) / Double(ratings.count)
                    HubStars(score: score)
                    Text(score.formatted(.number.precision(.fractionLength(1)))).monospacedDigit()
                    Text(String(localized: "\(ratings.count.formatted()) 人评分")).foregroundStyle(Color.muted)
                }
            }
            Spacer(minLength: 0)
            POSIconButton(symbol: saved ? "bookmark.fill" : "bookmark",
                          label: saved ? String(localized: "取消收藏") : String(localized: "收藏到这台 Mac")) {
                hub.toggleBookmark(channel)
            }
        }.font(.posControl).foregroundStyle(Color.hint)
    }

    private var discussion: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack(spacing: POS.posSpace8) {
                Label(String(localized: "最热评论"), systemImage: "hand.thumbsup")
                    .font(.posTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if case .loaded = feed {
                    POSIconButton(symbol: "arrow.clockwise", label: String(localized: "刷新评价")) { refresh += 1 }
                }
                Link(String(localized: "查看更多"), destination: channel.allURL)
                    .font(.posControl).foregroundStyle(Color.iris).help(String(localized: "在 GitHub 查看评价"))
            }
            switch feed {
            case .idle, .loading:
                EmptyView()
            case .unavailable:
                Button(String(localized: "重试")) { refresh += 1 }.buttonStyle(POSChoice())
            case .loaded(let ratings):
                let reviews = ratings.filter { !$0.comment.isEmpty }
                if reviews.isEmpty {
                    Text(String(localized: "还没有人写下使用感受。")).font(.posControl).foregroundStyle(Color.muted)
                } else {
                    ForEach(reviews.prefix(3)) { review in HubReviewCard(review: review) }
                }
            }
        }
    }
}

private struct HubStars: View {
    let score: Double

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { position in
                let part = score - Double(position - 1)
                Image(systemName: part >= 0.75 ? "star.fill" : part >= 0.25 ? "star.leadinghalf.filled" : "star")
            }
        }.font(.system(size: 12)).foregroundStyle(.orange).accessibilityHidden(true)
    }
}

private struct HubRatingEditor: View {
    let channel: HubRatingChannel
    @Environment(\.openURL) private var openURL
    @State private var stars = 0
    @State private var hovering: Int?
    @State private var comment = ""
    @State private var openFailed = false
    @FocusState private var editing: Bool

    var body: some View {
        let draft = channel.draft(stars: stars, comment: comment)
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            Text(String(localized: "快速评价")).font(.posTitle).accessibilityAddTraits(.isHeader)
            HStack(spacing: 5) {
                ForEach(1...5, id: \.self) { position in
                    let active = position <= (hovering ?? stars)
                    let label = String(localized: "\(position.formatted()) 星")
                    Button {
                        stars = position
                    } label: {
                        Image(systemName: active ? "star.fill" : "star")
                            .font(.system(size: 21)).foregroundStyle(active ? Color.orange : Color.muted)
                            .frame(width: 29, height: 29).contentShape(Rectangle())
                    }
                    .accessibilityLabel(label).help(label)
                    .accessibilityAddTraits(stars == position ? .isSelected : [])
                    .onHover { inside in
                        if inside { hovering = position } else if hovering == position { hovering = nil }
                    }
                }
            }
            TextEditor(text: $comment)
                .font(.posReading).scrollContentBackground(.hidden).focused($editing)
                .frame(height: 56).padding(.vertical, 9).padding(.horizontal, 7)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
                .overlay(RoundedRectangle(cornerRadius: POS.posRadiusControl)
                    .strokeBorder(editing ? POS.posLineFocus : POS.posLineStrong))
                .overlay(alignment: .topLeading) {
                    if comment.isEmpty {
                        Text(String(localized: "写下你的使用感受（选填）")).font(.posReading)
                            .foregroundStyle(Color.muted).padding(.horizontal, 12).padding(.vertical, 9)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(String(localized: "使用感受"))
            HStack(spacing: POS.posSpace8) {
                Text(verbatim: "\(comment.count)/500").font(.posControl).monospacedDigit()
                    .foregroundStyle(comment.count > 500 ? POS.posTextDanger : Color.hint)
                Spacer()
                Button {
                    guard let draft else { return }
                    openURL(draft) { accepted in openFailed = !accepted }
                } label: {
                    Label(String(localized: "前往 GitHub 发布"), systemImage: "arrow.up.right")
                }.buttonStyle(POSChoice(primary: true)).disabled(draft == nil)
            }
            if openFailed {
                Text(String(localized: "无法打开 GitHub，请重试。")).foregroundStyle(POS.posTextWarning)
            } else if comment.count > 500 || (stars > 0 && draft == nil) {
                Text(String(localized: "请缩短评价后再试。")).foregroundStyle(POS.posTextWarning)
            } else {
                Text(String(localized: "评价将在 GitHub 确认后公开，请勿填写私人信息。")).foregroundStyle(Color.muted)
            }
        }.font(.posControl)
    }
}

private struct HubReviewCard: View {
    let review: HubRating

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace12) {
            HStack(spacing: POS.posSpace8) {
                Text(verbatim: String(review.author.prefix(1)).uppercased()).font(.posMeta)
                    .frame(width: 24, height: 24).background(Color.white, in: Circle())
                    .accessibilityHidden(true)
                Link(destination: review.url) { Text(verbatim: review.author).font(.posTitle).lineLimit(1) }
                Spacer(minLength: 0)
                HubStars(score: Double(review.stars))
                    .accessibilityElement().accessibilityLabel(String(localized: "\(review.stars.formatted()) 星"))
                Text(review.date, format: .dateTime.year().month().day()).font(.posMeta).foregroundStyle(Color.hint)
            }
            Text(verbatim: review.comment).font(.posReading).lineSpacing(3)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Link(destination: review.url) {
                Label(review.likes.formatted(), systemImage: "hand.thumbsup")
                    .font(.posControl).foregroundStyle(Color.hint)
            }.help(String(localized: "前往 GitHub 为评论点赞"))
        }
        .padding(POS.posSpace12)
        .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
    }
}
