import SwiftUI

/// Fill the public form using only the author's explicit input. GitHub handles identity and submission.
struct HubSubmission {
    static let form = URL(string: "https://github.com/2049lab/personos-hub/issues/new?template=publish.yml")!
    private static let docs = "https://github.com/2049lab/personos-hub/blob/main/docs/"
    static let guide = URL(string: docs + (HubLabels.chinese ? "publishing.md#中文指南" : "publishing.md"))!
    static let development = URL(string: docs + (HubLabels.chinese ? "develop.md#中文速览" : "develop.md"))!

    var repository = ""
    var collector = ""
    var release = ""
    var directory = ""

    private var origin: String {
        var address = repository.trimmingCharacters(in: .whitespacesAndNewlines)
        if address.hasSuffix("/") { address.removeLast() }
        if address.hasSuffix(".git") { address.removeLast(4) }
        return address
    }
    private var slug: String { collector.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tag: String { release.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var path: String { directory.trimmingCharacters(in: .whitespacesAndNewlines) }

    var issue: String? {
        if !origin.isEmpty {
            let parts = origin.split(separator: "/")
            guard origin.range(of: #"^https://github[.]com/[a-zA-Z0-9]+(-[a-zA-Z0-9]+)*/[a-zA-Z0-9._-]{1,100}$"#,
                               options: .regularExpression) != nil,
                  parts[2].count <= 39, ![".", ".."].contains(parts[3]), !origin.lowercased().hasSuffix(".git") else {
                return String(localized: "请填写 GitHub 公开仓库的 HTTPS 地址。")
            }
        }
        if !slug.isEmpty && (slug.count > 80 || slug.range(of: #"^[a-z][a-z0-9]*(-[a-z0-9]+)*$"#, options: .regularExpression) == nil) {
            return String(localized: "采集器 ID 以小写字母开头，可使用数字和连字符。")
        }
        if !tag.isEmpty && (tag.count > 255 || tag.contains("..") ||
            tag.components(separatedBy: "/").contains(where: {
                $0.range(of: #"^[A-Za-z0-9_@+-][A-Za-z0-9._@+-]*$"#, options: .regularExpression) == nil ||
                    $0.hasSuffix(".") || $0.hasSuffix(".lock")
            })) {
            return String(localized: "请填写发布标签或提交编号。")
        }
        if !path.isEmpty && (path.count > 255 || path.components(separatedBy: "/").contains(where: {
            $0.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) == nil || [".", "..", ".git"].contains($0.lowercased())
        })) {
            return String(localized: "请填写相对仓库根目录的路径。")
        }
        return nil
    }

    var url: URL? {
        guard !origin.isEmpty, !slug.isEmpty, issue == nil,
              var parts = URLComponents(url: Self.form, resolvingAgainstBaseURL: false) else { return nil }
        parts.queryItems?.append(contentsOf: [
            URLQueryItem(name: "repository", value: origin),
            URLQueryItem(name: "collector", value: slug),
            URLQueryItem(name: "release", value: tag.isEmpty ? "latest" : tag)
        ])
        if !path.isEmpty { parts.queryItems?.append(URLQueryItem(name: "directory", value: path)) }
        // HTML form decoders otherwise interpret the plus sign in a release tag as a space.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }
}

struct HubSubmissionView: View {
    @State private var draft = HubSubmission()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @FocusState private var focus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(String(localized: "发布我的采集器")).font(.system(size: 23, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(String(localized: "在 GitHub 补充验证结果，提交给 PersonOS Hub 审核。"))
                    .foregroundStyle(Color.hint)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                field(String(localized: "公开仓库"), "https://github.com/owner/repo", $draft.repository)
                field(String(localized: "采集器 ID"), String(localized: "例如 reading-log"), $draft.collector)
                field(String(localized: "版本"), String(localized: "最新正式版，可指定标签或提交"), $draft.release)
                field(String(localized: "子目录"), String(localized: "留空使用仓库根目录"), $draft.directory)
            }
            if let issue = draft.issue {
                Text(issue).foregroundStyle(POS.posTextWarning)
            }
            HStack(spacing: 15) {
                Link(String(localized: "发布指南"), destination: HubSubmission.guide).foregroundStyle(Color.iris)
                Link(String(localized: "空白申请表"), destination: HubSubmission.form).foregroundStyle(Color.iris)
                Spacer()
                Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                Button(String(localized: "前往 GitHub")) {
                    if let url = draft.url {
                        openURL(url) { accepted in if accepted { dismiss() } }
                    }
                }.buttonStyle(POSChoice(primary: true)).keyboardShortcut(.defaultAction).disabled(draft.url == nil)
            }
        }
        .font(.system(size: 15)).padding(POS.posSpace24).frame(width: HubLabels.chinese ? 510 : 560)
        .background(Color.white).foregroundStyle(Color.ink).tint(Color.iris)
        .onAppear { focus = String(localized: "公开仓库") }
    }

    private func field(_ name: String, _ placeholder: String, _ value: Binding<String>) -> some View {
        GridRow {
            Text(name).fixedSize()
            TextField("", text: value, prompt: Text(placeholder).foregroundColor(Color.muted))
                .focused($focus, equals: name)
                .accessibilityLabel(name)
                .textFieldStyle(.plain).padding(.horizontal, POS.posSpace12).frame(height: POS.posSpace40)
                .background(Color.soft, in: RoundedRectangle(cornerRadius: POS.posRadiusControl))
        }
    }
}
