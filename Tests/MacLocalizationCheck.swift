import Foundation

// This executable lives in a disposable bundle and never launches PersonOS.
@main enum MacLocalizationCheck {
    static func main() {
        let english = CommandLine.arguments[1] == "en"
        func expect(_ value: String, _ zh: String, _ en: String) {
            precondition(value == (english ? en : zh), "Unexpected localization: \(value)")
        }

        expect(String(localized: "你的个人记忆库"), "你的个人记忆库", "Your personal memory library")
        expect(String(localized: "进入时间线"), "进入时间线", "Open Timeline")
        expect(AppUpdateChannel.stable.title, "正式版", "Stable")
        expect(AppUpdateChannel.preview.title, "预览版", "Preview")
        let title = String(localized: "开始使用 PersonOS")
        expect(String(localized: "第 \(String(9)) 步，\(title)"),
               "第 9 步，开始使用 PersonOS", "Step 9, Get started with PersonOS")
        let reason = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        precondition(reason?.hasPrefix(english ? "PersonOS connects" : "与已配对") == true)
        precondition(String(localized: "未收录的测试文本") == "未收录的测试文本")
        print("OK", Bundle.main.preferredLocalizations, english ? "English" : "Chinese")
    }
}
