import SwiftUI

extension ConnectedSource {
    var name: String {
        switch self {
        case .mail: String(localized: "邮件")
        case .contacts: String(localized: "通讯录")
        case .calendar: String(localized: "Google 日历")
        case .tasks: "Google Tasks"
        case .people: String(localized: "Google 通讯录")
        case .gmail: "Gmail"
        case .drive: String(localized: "Google 云端硬盘")
        case .github: "GitHub"
        }
    }

    var summary: String {
        switch self {
        case .mail:
            String(localized: "从 Mac「邮件」选择邮箱，保存近 7 天和之后新邮件的主题、收件时间与原邮件链接。不读取正文或附件。")
        case .contacts:
            String(localized: "选择通讯录、分组或联系人，保存姓名和组织。电话和邮箱由你选择。")
        case .calendar:
            String(localized: "选择日历，保存过去 7 天至未来 14 天的日程。已连接到 Mac 日历的内容无需重复选择。")
        case .tasks:
            String(localized: "选择清单，保存未完成任务和近 30 天完成的任务，包括备注和日期。")
        case .people:
            String(localized: "选择要保存姓名和组织的联系人。已通过 Mac 通讯录同步的联系人无需重复选择。")
        case .gmail:
            String(localized: "保存收件箱最近 50 封及之后新邮件的主题、时间和链接。不读取正文或附件。已连接到 Mac 邮件的账户无需重复连接。")
        case .drive:
            String(localized: "在浏览器中选择文档、表格或幻灯片。Google 授权包含修改所选文件的权限，PersonOS 只读取内容。")
        case .github:
            String(localized: "使用本机 GitHub CLI 已登录的账号。从选定仓库同步最近 100 条与你有关的议题和拉取请求，包括标题、状态、时间与链接。")
        }
    }

    var options: [(key: String, title: String)] {
        switch self {
        case .mail, .gmail: [("sender", String(localized: "包含发件人"))]
        case .contacts, .people: [("email", String(localized: "包含邮箱")), ("phone", String(localized: "包含电话号码"))]
        default: []
        }
    }

    var singleChoice: Bool { limit == 1 }

    var limit: Int {
        switch self {
        case .mail: 16
        case .contacts: 10_000
        case .people: 1_000
        case .calendar, .tasks: 20
        case .gmail: 1
        case .drive: 10
        case .github: 8
        }
    }

    @ViewBuilder func icon(size: CGFloat) -> some View {
        switch self {
        case .mail: AppIcon(logo: nil, symbol: "envelope.fill", tint: .blue, size: size, applications: ["com.apple.mail"])
        case .contacts: AppIcon(logo: nil, symbol: "person.crop.rectangle", size: size, applications: ["com.apple.AddressBook"])
        default:
            AppIcon(logo: AppIcon.image(at: "CloudApps/Icons/" + rawValue.replacingOccurrences(of: "-", with: "") + ".png"),
                    symbol: self == .people ? "person.crop.circle.fill" : "chevron.left.forwardslash.chevron.right",
                    tint: .blue, size: size, scale: 0.74)
        }
    }
}
