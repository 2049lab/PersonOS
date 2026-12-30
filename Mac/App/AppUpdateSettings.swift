import SwiftUI

struct AppUpdateSettings: View {
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        POSFormGroup {
            POSFormRow(title: "PersonOS", icon: "app") {
                Text("\(updates.version) (\(updates.build))").foregroundStyle(Color.muted)
                if case .direct(let channel) = updates.source {
                    Text(channel.title).foregroundStyle(Color.hint)
                    Button("检查更新…", action: updates.checkForUpdates)
                        .buttonStyle(POSChoice()).disabled(!updates.canCheck)
                }
            }
            switch updates.source {
            case .direct:
                POSFormRow(title: "自动检查更新", icon: "arrow.triangle.2.circlepath") {
                    Toggle("自动检查更新", isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                }
            case .homebrew:
                POSFormRow(title: "由 Homebrew 管理更新", icon: "terminal") {
                    Text(AppUpdates.brewCommand).monospaced().textSelection(.enabled)
                }
            case .unavailable:
                POSFormRow(title: "无法检查更新", icon: "exclamationmark.triangle") {
                    Link("前往发布页", destination: URL(string: "https://github.com/2049lab/PersonOS/releases")!)
                }
            case .local:
                EmptyView()
            }
        }
        if case .direct = updates.source {
            Text(updates.automatic
                ? "启动、唤醒和运行期间每小时检查更新。由你决定何时安装。"
                : "自动检查已关闭。你仍可手动检查更新。")
                .font(.posControl).foregroundStyle(Color.hint)
        }
    }
}
