import AppKit
import SwiftUI

/// Browser choices have independent host manifests. Registration alone cannot establish
/// whether the user loaded, enabled or has since removed the extension.
struct BrowserConnectionView: View {
    let enabled: Bool
    @Binding var changing: Bool
    @State private var browser = BrowserExtension.Browser.chrome
    @State private var registration: BrowserExtension.Registration?
    @State private var checkingSince: Date?
    @State private var lastContact: Date?
    @State private var confirmed = false
    @State private var installation: BrowserExtension.Destination?
    @State private var copied = false
    @State private var issue = ""
    @State private var conflict = false

    private var installer: BrowserExtension {
        let support = ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil
            ? Library.support.deletingLastPathComponent() : Library.support.appendingPathComponent("Application Support")
        return BrowserExtension(app: Bundle.main.bundleURL, applicationSupport: support)
    }

    var body: some View {
        if Library.separateInstall {
            Label(String(localized: "独立资料库不连接浏览器扩展。"), systemImage: "lock")
                .font(.posControl).foregroundStyle(Color.hint)
        } else {
            connection
        }
    }

    @ViewBuilder private var connection: some View {
        POSFormGroup {
            POSFormRow(title: String(localized: "浏览器"), icon: "globe") {
                Picker(String(localized: "浏览器"), selection: $browser) {
                    ForEach(BrowserExtension.Browser.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(changing)
            }
            POSFormRow(title: String(localized: "安装到 \(browser.rawValue)"), icon: "puzzlepiece.extension") {
                Button(String(localized: "打开商店")) { start(.store) }.buttonStyle(POSChoice(primary: true))
                Button(String(localized: "加载预览版")) { start(.preview) }.buttonStyle(POSChoice())
            }.disabled(!enabled || changing)
            if enabled, let folder = installation?.folder {
                POSFormRow(title: String(localized: "预览版目录"), icon: "folder") {
                    Button(copied ? String(localized: "已复制") : String(localized: "复制路径")) {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(folder.path, forType: .string)
                    }.buttonStyle(POSChoice())
                    Button(String(localized: "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                        .buttonStyle(POSChoice())
                }
            }
            POSFormRow(title: status, icon: "link") {
                if conflict {
                    Button(String(localized: "查看注册位置")) {
                        NSWorkspace.shared.activateFileViewerSelecting([installer.host(for: browser)])
                    }.buttonStyle(POSChoice())
                }
                Button(registration == .missing ? String(localized: "连接已有扩展") : String(localized: "检测连接")) { start(.check) }
                    .buttonStyle(POSChoice()).disabled(!enabled || changing)
            }
        }
        VStack(alignment: .leading, spacing: POS.posSpace8) {
            if enabled, !issue.isEmpty {
                Text(issue).foregroundStyle(POS.posTextDanger).textSelection(.enabled)
            }
            Text(hint).foregroundStyle(Color.hint)
        }
        .font(.posControl).fixedSize(horizontal: false, vertical: true).lineSpacing(3)
        .onChange(of: browser, initial: true) { reset() }
        .onChange(of: enabled) { reset() }
        .task(id: checkingSince) {
            guard let since = checkingSince else { return }
            for _ in 0..<90 {
                if let date = browser.lastContact(in: Library.support, since: since) {
                    confirmed = true
                    lastContact = date
                    checkingSince = nil
                    installation = nil
                    issue = ""
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            checkingSince = nil
            issue = String(localized: "未收到 \(browser.rawValue) 的连接确认。请检查扩展已启用，重新加载后点「检测连接」，再打开工具栏的 PersonOS。")
        }
    }

    private var status: String {
        if !enabled { return String(localized: "剪藏已暂停") }
        if changing { return String(localized: "正在准备…") }
        if checkingSince != nil { return String(localized: "等待扩展确认…") }
        if confirmed { return String(localized: "连接已确认") }
        if let lastContact {
            let date = lastContact.formatted(date: .numeric, time: .shortened)
            return String(localized: "上次连接 \(date)")
        }
        switch registration {
        case .current: return String(localized: "已注册，待确认")
        case .legacy: return String(localized: "本机连接器待更新")
        case .missing: return String(localized: "本机连接器未注册")
        case nil: return String(localized: "请检查本机连接器")
        }
    }

    private var hint: String {
        if !enabled { return String(localized: "请先在下方允许访问剪藏。") }
        if conflict { return String(localized: "请保留已有注册文件，核对安装位置后重新检测。") }
        let check = String(localized: "请在普通网页重新打开工具栏的 PersonOS，在「更多」中查看连接。")
        if installation?.folder != nil {
            return String(localized: "在扩展管理页（chrome://extensions/）开启「开发者模式」，点「加载已解压的扩展程序」。按 ⇧⌘G 粘贴复制的路径。更新后请重新加载。\(check)")
        }
        if installation?.page != nil {
            return String(localized: "在商店确认添加 PersonOS。若商店不可用，点「加载预览版」。\(check)")
        }
        if checkingSince != nil { return check }
        if confirmed { return String(localized: "已收到 \(browser.rawValue) 扩展的连接确认。现在可以预览并保存剪藏。") }
        if lastContact != nil { return String(localized: "上次连接仅代表扩展当时可用。点「检测连接」后重新打开扩展即可确认。") }
        return String(localized: "只为所选浏览器注册本机连接器。商店不可用时可加载随附预览版。已有扩展可直接连接，无需重装。")
    }

    private func reset() {
        checkingSince = nil
        installation = nil
        copied = false
        issue = ""
        conflict = false
        registration = nil
        lastContact = nil
        confirmed = false
        guard !Library.separateInstall, enabled else { return }
        do {
            registration = try installer.registration(for: browser)
            if registration == .current { lastContact = browser.lastContact(in: Library.support) }
        } catch {
            conflict = error as? BrowserExtension.Failure == .conflict
            issue = error.localizedDescription
        }
    }

    private func start(_ route: BrowserExtension.Route) {
        guard !Library.separateInstall, enabled, !changing else { return }
        reset()
        guard registration != nil else { return }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleIdentifier) else {
            issue = String(localized: "未找到 \(browser.rawValue)。请先安装浏览器，再重试。")
            return
        }
        changing = true
        let installer = installer, selected = browser
        Task {
            defer { changing = false }
            do {
                let destination = try await Task.detached(priority: .userInitiated) {
                    try installer.prepare(for: selected, route: route)
                }.value
                guard enabled, browser == selected else { return }
                registration = .current
                installation = destination
                checkingSince = Date()
                if let folder = destination.folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                if let page = destination.page {
                    _ = try await NSWorkspace.shared.open([page], withApplicationAt: application, configuration: .init())
                }
            } catch {
                if let page = installation?.page {
                    issue = String(localized: "请在 \(selected.rawValue) 的地址栏打开 \(page.absoluteString)")
                } else {
                    conflict = error as? BrowserExtension.Failure == .conflict
                    issue = error.localizedDescription
                }
            }
        }
    }
}
