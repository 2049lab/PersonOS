import SwiftUI

/// Resolve only addresses the owner saved. No requests for titles, favicons or remote previews.
struct JournalLink: Hashable, Identifiable {
    let url: URL
    let host: String
    var id: URL { url }

    var site: String {
        switch host {
        case "mp.weixin.qq.com": "微信公众号"
        case "www.youtube.com", "youtube.com", "youtu.be": "YouTube"
        case "www.bilibili.com", "b23.tv": "哔哩哔哩"
        case "www.xiaohongshu.com", "xhslink.com": "小红书"
        default: host
        }
    }

    init?(_ string: String?) {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines), raw.utf8.count <= 4096,
              !raw.contains("\\"), raw.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.user == nil, url.password == nil,
              let domain = url.host()?.lowercased(), !domain.isEmpty else { return nil }
        self.url = url
        self.host = domain
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func containsLink(_ text: String) -> Bool {
        guard text.localizedCaseInsensitiveContains("http"), let detector else { return false }
        var found = false
        detector.enumerateMatches(in: text, range: NSRange(text.startIndex..., in: text)) { match, _, stop in
            if let match, let range = Range(match.range, in: text), JournalLink(String(text[range])) != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// Collapse long URLs in the card only. Details and exports always show the original.
    static func separate(_ text: String, into links: inout [Self]) -> String {
        guard text.localizedCaseInsensitiveContains("http"), let detector else { return text }
        var output = "", cursor = text.startIndex
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text), let link = Self(String(text[range])) else { continue }
            if !links.contains(link) {
                guard links.count < 8 else { break }
                links.append(link)
            }
            output += text[cursor..<range.lowerBound]
            cursor = range.upperBound
        }
        output += text[cursor...]
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct JournalLinkView: View {
    let link: JournalLink
    var body: some View {
        Link(destination: link.url) {
            HStack(spacing: 10) {
                Image(systemName: "link").font(.callout.weight(.medium))
                Text(verbatim: link.site).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                if link.site != link.host {
                    Text(verbatim: link.host).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 13).frame(minHeight: 46)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("打开原文")
    }
}
