import SwiftUI

/// Displayed only after authentication, before the workspace or sync services
/// start. Never show a filename, a record, or a raw worker error on this screen.
struct LibraryRecovery: View {
    let error: Error?
    let retry: (Bool) -> Void
    let lock: () -> Void
    @State private var confirming = false

    private var reason: String {
        if let failure = error as? StoreUpgrade.Failure { return failure.localizedDescription }
        if let failure = error as? LocalFailure, failure.databaseBusy { return failure.message }
        return String(localized: "请检查磁盘空间、文件权限和旧版附件是否完整。原资料和配对信息会保留。")
    }

    var body: some View {
        VStack(spacing: POS.posSpace16) {
            if let error {
                Text(String(localized: "资料库升级已暂停")).font(.posPage)
                Text(reason).font(.posReading).foregroundStyle(Color.hint)
                    .multilineTextAlignment(.center).frame(maxWidth: 400)
                HStack {
                    Button(String(localized: "锁定"), action: lock).buttonStyle(POSChoice())
                    if case StoreUpgrade.Failure.interrupted = error {
                        Button(String(localized: "恢复升级前备份…")) { confirming = true }.buttonStyle(POSChoice(primary: true))
                    } else {
                        Button(String(localized: "重试")) { retry(false) }.buttonStyle(POSChoice(primary: true))
                    }
                }
            } else {
                ProgressView()
                Text(String(localized: "正在检查并升级本机资料库…")).font(.posReading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { POSBackdrop() }
        .foregroundStyle(Color.ink)
        .alert(String(localized: "恢复本次升级前的资料库？"), isPresented: $confirming) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "核验并恢复")) { retry(true) }
        } message: {
            Text(String(localized: "仅在原资料库和日志均不存在时恢复本机备份。不会覆盖现有文件、原件或配对信息。"))
        }
    }
}
