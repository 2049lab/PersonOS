import SwiftUI

struct HealthConnectorDetail: View {
    let m: PersonModel
    @ObservedObject var phone: MacPhoneLink
    @Environment(\.dismiss) private var dismiss
    @State private var summary = MacHealthStore.Summary()
    @State private var direct = false
    @State private var browsing = false
    @State private var issue = false
    @State private var confirming = false
    @State private var clearFailed = false
    private let store = MacHealthStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            POSFormGroup {
                POSFormRow(title: "iPhone", icon: "iphone") {
                    if !phone.paired {
                        Button(String(localized: "前往配对")) { dismiss(); m.openSettings(.devices) }.buttonStyle(POSChoice())
                    } else {
                        if direct { Circle().fill(POS.posTextSuccess).frame(width: 6, height: 6) }
                        Text(direct ? String(localized: "已直连") : phone.online ? String(localized: "已配对，等待直连") : String(localized: "连接已中断"))
                            .foregroundStyle(Color.hint)
                    }
                }
                if issue {
                    POSFormRow(title: String(localized: "健康记录"), icon: "exclamationmark.circle") {
                        Text(String(localized: "无法读取本机副本")).foregroundStyle(POS.posTextWarning)
                    }
                } else if summary.hasRecords {
                    POSNavigationRow(title: String(localized: "查看记录"), icon: "chart.xyaxis.line",
                                     value: summary.receiving ? String(localized: "刚刚收到更新") : String(localized: "本机副本")) { browsing = true }
                } else {
                    POSFormRow(title: String(localized: "健康同步"), icon: "arrow.down.circle") {
                        Text(summary.lastContact == nil ? String(localized: "等待 iPhone 同步") : direct ? String(localized: "已连接，暂未收到记录") : String(localized: "等待 iPhone 直连"))
                            .foregroundStyle(Color.hint)
                    }
                }
                if let date = summary.lastReceived {
                    POSFormRow(title: String(localized: "上次接收"), icon: "clock") {
                        Text(date.formatted(date: .abbreviated, time: .standard)).monospacedDigit()
                            .foregroundStyle(Color.hint)
                    }
                }
            }
            if let batch = summary.batch {
                VStack(alignment: .leading, spacing: POS.posSpace8) {
                    HStack {
                        Text(String(localized: "正在同步"))
                        Spacer()
                        Text(String(localized: "\(batch.completed.formatted())/\(batch.total.formatted()) 项 · \(batch.changes.formatted()) 条"))
                            .monospacedDigit().foregroundStyle(Color.hint)
                    }.font(.posControl)
                    ProgressView(value: Double(batch.completed), total: Double(batch.total))
                        .progressViewStyle(.linear)
                }
            } else if let guide {
                Text(guide).font(.posReading).foregroundStyle(Color.hint)
                    .fixedSize(horizontal: false, vertical: true).lineSpacing(3)
            }
            HStack {
                Text(String(localized: "仅在本机加密保存，不向 AI 提供。")).foregroundStyle(Color.muted)
                Spacer()
                if summary.hasRecords {
                    Button(String(localized: "清除本机副本")) { confirming = true }.foregroundStyle(Color.hint)
                }
            }.font(.posControl)
        }
        .task {
            while !Task.isCancelled {
                direct = phone.paired && (phone.lastDirectContact.map { Date.now.timeIntervalSince($0) < 12 } ?? false)
                do {
                    let value = try await store.summary()
                    try Task.checkCancellation()
                    summary = value
                    issue = false
                } catch is CancellationError { return }
                catch { issue = true }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .sheet(isPresented: $browsing) { MacHealthView() }
        .alert(String(localized: "清除 Mac 上的所有健康副本？"), isPresented: $confirming) {
            Button(String(localized: "取消"), role: .cancel) {}
            Button(String(localized: "清除"), role: .destructive) {
                Task {
                    do {
                        try await store.clear()
                        summary = .init()
                    } catch { clearFailed = true }
                }
            }
        } message: { Text(String(localized: "Apple 健康原件不受影响。再次同步需在手机上重新开启。")) }
        .alert(String(localized: "清除失败，请重试"), isPresented: $clearFailed) { Button(String(localized: "好")) {} }
    }

    private var guide: String? {
        if issue { return String(localized: "请检查 Mac 钥匙串是否已解锁。") }
        if !phone.paired { return String(localized: "配对 iPhone 后，在手机的 PersonOS 中开启「同步到 Mac」。") }
        if summary.hasRecords {
            return String(localized: "iPhone 上的 PersonOS 在前台时每 3 分钟检查更新。Mac 端锁定后仍可接收。")
        }
        if !phone.online { return String(localized: "请在「设置 → AI 与设备」检查 iPhone 配对状态，恢复连接后再同步。") }
        if summary.lastContact == nil {
            return String(localized: "在 iPhone 的 PersonOS 中，点「记录」左上角的筛选按钮，选择「Apple 健康」。确认读取权限后，打开「同步到 Mac」。")
        }
        if direct { return String(localized: "请在 iPhone 上查看同步进度。若同步完成后仍为空，请检查 Apple 健康中的读取权限。") }
        return String(localized: "请让两端连接同一局域网并打开 PersonOS，继续同步。")
    }
}
