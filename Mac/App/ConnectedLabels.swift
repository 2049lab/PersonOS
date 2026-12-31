import SwiftUI

extension ConnectedSource {
    var name: String {
        switch self {
        case .mail: String(localized: "邮件")
        case .contacts: String(localized: "通讯录")
        case .github: "GitHub"
        }
    }

    var summary: String {
        switch self {
        case .mail:
            String(localized: "从 Mac「邮件」选择邮箱，保存近 7 天和之后新邮件的主题、收件时间与原邮件链接。不读取正文或附件。")
        case .contacts:
            String(localized: "选择通讯录、分组或联系人，保存姓名和组织。电话和邮箱由你选择。")
        case .github:
            String(localized: "使用本机 GitHub CLI 已登录的账号。从选定仓库同步最近 100 条与你有关的议题和拉取请求，包括标题、状态、时间与链接。")
        }
    }

    var options: [(key: String, title: String)] {
        switch self {
        case .mail: [("sender", String(localized: "包含发件人"))]
        case .contacts: [("email", String(localized: "包含邮箱")), ("phone", String(localized: "包含电话号码"))]
        case .github: []
        }
    }

    var limit: Int {
        switch self {
        case .mail: 16
        case .contacts: 10_000
        case .github: 8
        }
    }

    @ViewBuilder func icon(size: CGFloat) -> some View {
        switch self {
        case .mail: AppIcon(logo: nil, symbol: "envelope.fill", tint: .blue, size: size, applications: ["com.apple.mail"])
        case .contacts: AppIcon(logo: nil, symbol: "person.crop.rectangle", size: size, applications: ["com.apple.AddressBook"])
        case .github:
            AppIcon(logo: AppIcon.image(at: "CloudApps/Icons/github.png"),
                    symbol: "chevron.left.forwardslash.chevron.right",
                    tint: .blue, size: size, scale: 0.74)
        }
    }
}
