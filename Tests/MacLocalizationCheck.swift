import Foundation

// This executable lives in a disposable bundle and never launches PersonOS.
@main enum MacLocalizationCheck {
    static func main() {
        let english = LocalizationProbe.language() == "en"
        func expect(_ value: String, _ zh: String, _ en: String) {
            LocalizationProbe.require(value == (english ? en : zh), "Unexpected localization: \(value)")
        }

        expect(String(localized: "你的个人记忆库"), "你的个人记忆库", "Your personal memory library")
        expect(String(localized: "进入时间线"), "进入时间线", "Open Timeline")
        expect(AppUpdateChannel.stable.title, "正式版", "Stable")
        expect(AppUpdateChannel.preview.title, "预览版", "Preview")
        expect(String(localized: "设置"), "设置", "Settings")
        expect(String(localized: "已保存到这台 Mac"), "已保存到这台 Mac", "Saved on this Mac")
        expect(MacLockPolicy.strict.preset, "严格", "Strict")
        expect(LockInterval.tenMinutes.title, "10 分钟", "10 min")
        expect(String(localized: "配对 iPhone"), "配对 iPhone", "Pair iPhone")
        expect(String(localized: "同步状态"), "同步状态", "Sync Status")
        let pending = 3, delivered = 12
        expect(String(localized: "排队 \(pending.formatted()) · 已送达 \(delivered.formatted())"),
               "排队 3 · 已送达 12", "Queued 3 · Delivered 12")
        let title = String(localized: "开始使用 PersonOS")
        expect(String(localized: "第 \(String(9)) 步，\(title)"),
               "第 9 步，开始使用 PersonOS", "Step 9, Get started with PersonOS")
        let reason = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        LocalizationProbe.require(reason?.hasPrefix(english ? "PersonOS connects" : "与已配对") == true, "Permission prompt missing or in the wrong language")
        LocalizationProbe.require(String(localized: "未收录的测试文本") == "未收录的测试文本", "Missing-key fallback failed")
        print("OK", Bundle.main.preferredLocalizations, english ? "English" : "Chinese")
    }
}
