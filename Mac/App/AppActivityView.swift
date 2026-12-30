import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppActivityView: View {
    @ObservedObject var store: AppActivityStore
    let filesAllowed: Bool
    @State private var selectionIssue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: POS.posSpace16) {
            POSFormGroup {
                POSFormRow(title: String(localized: "记录应用使用时长"), icon: "clock") {
                    Toggle(String(localized: "记录应用使用时长"), isOn: Binding(get: { store.enabled }, set: { store.setEnabled($0) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .disabled(!filesAllowed && !store.enabled)
                }
                POSFormRow(title: store.excluded.isEmpty ? String(localized: "排除应用") : String(localized: "已排除 \(store.excluded.count.formatted()) 个应用"), icon: "minus.circle") {
                    Button(String(localized: "选择应用…"), action: chooseApps).buttonStyle(POSChoice())
                }
                if !store.excluded.isEmpty { exclusions }
            }
            if !store.issue.isEmpty || !selectionIssue.isEmpty {
                Text(store.issue.isEmpty ? selectionIssue : store.issue)
                    .font(.posReading).foregroundStyle(POS.posTextDanger)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !filesAllowed {
                if store.issue.isEmpty {
                    Text(String(localized: "请先在「授权 → 访问权限」中打开「文件与录音」。"))
                        .font(.posReading).foregroundStyle(Color.hint)
                }
            } else if !store.today.isEmpty {
                overview
            } else if store.enabled && store.issue.isEmpty {
                Text(String(localized: "有新的使用记录后，这里会显示今天的统计。"))
                    .font(.posReading).foregroundStyle(Color.hint)
            }
        }
    }

    private var exclusions: some View {
        let apps = store.excluded.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        return ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(apps, id: \.key) { id, name in
                    HStack(spacing: POS.posSpace12) {
                        Text(name).lineLimit(1).help(id)
                        Spacer()
                        POSIconButton(symbol: "xmark", label: String(localized: "从排除列表移除\(name)")) {
                            store.include(bundleID: id)
                        }
                    }
                    .font(.posReading).frame(height: POS.posSpace36)
                }
            }
        }
        .frame(height: POS.posSpace36 * CGFloat(min(apps.count, 3)))
        .scrollBounceBehavior(.basedOnSize).padding(.vertical, POS.posSpace4)
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "排除应用")
        panel.prompt = String(localized: "排除")
        panel.message = String(localized: "不再统计所选应用的使用时长。已记录的时长会保留。")
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.applicationBundle]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        selectionIssue = ""
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else {
                selectionIssue = String(localized: "无法识别部分应用的标识，已跳过。")
                continue
            }
            store.exclude(bundleID: id, name: url.deletingPathExtension().lastPathComponent)
        }
    }

    private var overview: some View {
        let total = store.today.reduce(0) { $0 + $1.seconds }
        return VStack(alignment: .leading, spacing: POS.posSpace8) {
            HStack {
                Text(String(localized: "今天")).accessibilityAddTraits(.isHeader)
                Text(String(localized: "\(store.today.count.formatted()) 个应用")).font(.posReading).foregroundStyle(Color.hint)
                Spacer()
                Text(Self.duration(total)).monospacedDigit()
            }.font(.posSection)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.today, id: \.bundleID) { app in
                        HStack(spacing: POS.posSpace12) {
                            Text(app.name).lineLimit(1).truncationMode(.middle).help(app.bundleID)
                                .frame(width: 150, alignment: .leading)
                            ProgressView(value: Double(app.seconds), total: Double(max(1, total)))
                                .progressViewStyle(.linear).controlSize(.small).tint(.orange)
                                .accessibilityHidden(true)
                            Text(Self.duration(app.seconds)).monospacedDigit()
                                .frame(width: 104, alignment: .trailing)
                        }
                        .font(.posReading).frame(height: POS.posSpace32)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .frame(height: POS.posSpace32 * CGFloat(min(store.today.count, 4)))
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private static func duration(_ seconds: Int) -> String {
        let minutes = seconds / 60
        if minutes == 0 { return String(localized: "不到 1 分钟") }
        if minutes < 60 { return String(localized: "\(minutes.formatted()) 分钟") }
        let hourCount = (minutes / 60).formatted()
        let hours = String(localized: "\(hourCount) 小时")
        let remainder = (minutes % 60).formatted()
        return minutes % 60 == 0 ? hours : String(localized: "\(hours) \(remainder) 分")
    }
}
