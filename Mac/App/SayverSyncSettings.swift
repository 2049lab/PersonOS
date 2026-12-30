import AppKit
import SwiftUI

/// The Mac collector, independent of the legacy chat connection, owns the persistent selection.
private struct SayverChannel: Identifiable, Decodable, Sendable {
    let id, title, detail: String
    let extra: Bool?
    let available, enabled: Bool
    let children: [SayverChannel]?

    // Match the collector’s stable option IDs. Keep its labels for unknown additions.
    var displayTitle: String {
        switch id {
        case "content": String(localized: "录音内容")
        case "transcript": String(localized: "原始转写")
        case "event": String(localized: "事件与摘要")
        case "activities": String(localized: "事件场景")
        case "audio": String(localized: "录音原声")
        case "memory": String(localized: "个人记忆")
        case "profile": String(localized: "个人画像")
        case "life": String(localized: "人生事件")
        case "chapter": String(localized: "日月年回顾")
        case "relations": String(localized: "人物关系")
        case "letter": String(localized: "人生来信")
        case "todo": String(localized: "待办")
        case "clips": String(localized: "声音收藏")
        default: title
        }
    }

    var displayDetail: String {
        switch id {
        case "transcript": String(localized: "逐字稿、说话人和发言时间")
        case "event": String(localized: "录音标题、事件时间和内容摘要")
        case "activities": String(localized: "场景标签和对应时段")
        case "audio": String(localized: "仅播放时读取音频，不在后台下载")
        case "profile": String(localized: "当前画像、历史变化和压力估计")
        case "life": String(localized: "长期经历、事实、进展和计划")
        case "chapter": String(localized: "按天、月和年整理的回顾")
        case "relations": String(localized: "人物、关系图和共同经历")
        case "letter": String(localized: "当前来信和历史来信")
        case "todo": String(localized: "待办事项、截止日期和完成状态")
        case "clips": String(localized: "环境声音的类别和时间，不含音频")
        default: detail
        }
    }

    var items: [SayverChannel] {
        guard let children, !children.isEmpty else { return [self] }
        return children
    }
}

private struct SayverConnectionHealth: Decodable, Sendable {
    let grantExpires: String?
    let error: String?

    private enum CodingKeys: String, CodingKey {
        case grantExpires = "grant_expires"
        case error
    }

    var renewalNotice: String? {
        if error == "grant-expired" { return String(localized: "授权已到期，同步已暂停") }
        guard let raw = grantExpires, error != "disconnected" else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expiry = parser.date(from: raw) else { return nil }
        if expiry.timeIntervalSinceNow <= 0 { return String(localized: "授权已到期，同步已暂停") }
        guard expiry.timeIntervalSinceNow < 86400 else { return nil }
        let label = expiry.formatted(.dateTime.month().day().hour().minute())
        return String(localized: "授权将于\(label)到期")
    }
}

private enum SayverSelectionError: LocalizedError {
    case busy, unavailable, interrupted, wrongAccount, registration

    init(result: Data) {
        switch String(decoding: result, as: UTF8.self).split(whereSeparator: \.isNewline).last {
        case "declined", "consent-timed-out": self = .interrupted
        case "account-mismatch": self = .wrongAccount
        case "registration-unavailable", "registration-mismatch", "login-required": self = .registration
        default: self = .unavailable
        }
    }

    var errorDescription: String? {
        switch self {
        case .busy: String(localized: "正在同步，请稍后重试。")
        case .interrupted: String(localized: "授权未完成，请重新扫码。")
        case .wrongAccount: String(localized: "账号不匹配，请用原账号扫码。")
        case .registration: String(localized: "连接已失效，原资料已保留。")
        case .unavailable: String(localized: "无法更新同步设置，请检查本机同步状态。")
        }
    }
}

struct SayverSyncSettings: View {
    private static let tool = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/bin/personos-sayver")
    static var installed: Bool {
        ProcessInfo.processInfo.environment["PERSONOS_HOME"] == nil &&
        FileManager.default.isExecutableFile(atPath: tool.path)
    }
    @State private var saved: [SayverChannel] = []
    @State private var selected = Set<String>()
    @State private var busy = false
    @State private var authorizing = false
    @State private var health: SayverConnectionHealth?
    @State private var issue: String?
    @State private var applied = false
    @State private var expanded: String?
    let close: () -> Void

    private var savedIDs: Set<String> {
        Set(saved.flatMap(\.items).filter(\.enabled).map(\.id))
    }

    private var changed: Set<String> { selected.symmetricDifference(savedIDs) }

    private var needsConsent: Bool {
        saved.flatMap(\.items).contains { selected.contains($0.id) && !$0.available }
    }

    private var renewal: String? {
        guard !selected.isEmpty, changed.isEmpty else { return nil }
        return health?.renewalNotice
    }

    private var status: String {
        if let renewal { return renewal }
        if needsConsent { return changed.isEmpty ? String(localized: "部分内容未获授权") : String(localized: "未获授权的内容会暂停同步") }
        if !changed.isEmpty { return String(localized: "有未保存的更改") }
        if applied { return String(localized: "已保存") }
        return selected.isEmpty ? String(localized: "已关闭全部同步") : String(localized: "同步间隔 15 分钟")
    }

    private func selection(_ row: SayverChannel) -> Binding<Bool> {
        Binding(get: { row.items.contains { selected.contains($0.id) } }, set: { value in
            applied = false
            for item in row.items {
                if !value { selected.remove(item.id) }
                else { selected.insert(item.id) }
            }
        })
    }

    private var height: CGFloat {
        switch expanded {
        case nil: 538
        case "more": 656
        default: 710
        }
    }

    private func heading(_ title: String, key: String, subtitle: String? = nil) -> some View {
        Button {
            expanded = expanded == key ? nil : key
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(expanded == key ? 90 : 0))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if let subtitle { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(expanded == key ? String(localized: "已展开") : String(localized: "已折叠")))
    }

    private func channel(_ row: SayverChannel, nested: Bool = false) -> some View {
        let count = row.items.filter { selected.contains($0.id) }.count
        let partial = count > 0 && count < row.items.count
        let children = row.children ?? []
        let title = row.displayTitle
        let names = children.filter { !partial || selected.contains($0.id) }.map(\.displayTitle).joined(separator: String(localized: "、"))
        let summary = partial ? String(localized: "已选 \(names)") : names
        let detail = children.isEmpty ? row.displayDetail : summary
        let subtitle = row.available ? detail : String(localized: "\(detail) · 需授权")
        return HStack(spacing: 12) {
            if children.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                heading(title, key: row.id, subtitle: subtitle)
            }
            Toggle(title, isOn: selection(row))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(Text(partial ? String(localized: "\(title)，部分开启") : title))
                .accessibilityHint(Text(children.isEmpty ? detail : String(localized: "统一切换组内各项")))
        }
        .padding(.leading, nested ? 22 : (children.isEmpty ? 16 : 0))
        .padding(.vertical, 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(String(localized: "Sayver 同步")).font(.title2.bold())
                Spacer()
                Text(String(localized: "正式环境 · 这台 Mac")).font(.callout).foregroundStyle(.secondary)
            }.padding(.horizontal, 24).padding(.top, 18)
            Form {
                if !saved.isEmpty {
                    Section {
                        ForEach(saved.filter { $0.extra != true }) { row in
                            channel(row)
                            if expanded == row.id {
                                ForEach(row.children ?? []) { child in
                                    channel(child, nested: true)
                                }
                            }
                        }
                    }
                    Section {
                        heading(String(localized: "更多设置"), key: "more")
                        if expanded == "more" {
                            ForEach(saved.filter { $0.extra == true }) { row in
                                channel(row, nested: true)
                            }
                        }
                    }
                }
            }.formStyle(.grouped).disabled(busy)
            Text(renewal != nil
                 ? String(localized: "用原账号扫码续期，保留本机的同步选择。续期不会扩大已有权限。")
                 : needsConsent && changed.isEmpty
                 ? String(localized: "部分内容尚未获准，其他项目照常同步。调整授权会请求全部读取权限，可在手机上缩小范围。如需更新登记，原连接会暂停。")
                 : String(localized: "开关只控制这台 Mac 的同步。关闭后，对应内容会从资料库和时间线移出，重新开启可恢复。Sayver 中的原件和授权不变。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.bottom, 14)
            Divider()
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    if authorizing { Text(String(localized: "请扫码授权，完成后将自动同步。")).font(.callout) }
                }
                else if let issue {
                    Text(issue).foregroundStyle(.orange).font(.callout)
                    if saved.isEmpty { Button(String(localized: "重试")) { run([]) } }
                } else if !saved.isEmpty {
                    Text(status).foregroundStyle(.secondary)
                }
                Spacer()
                Button(changed.isEmpty ? String(localized: "完成") : String(localized: "取消"), action: close).keyboardShortcut(.cancelAction)
                if renewal != nil {
                    Button(String(localized: "扫码续期")) { run([], renew: true) }
                } else if changed.isEmpty && needsConsent {
                    Button(String(localized: "调整授权")) { run([], renew: true, adjust: true) }
                } else {
                    Button(String(localized: "应用更改")) {
                        run(changed.sorted().map { key in
                            key + (selected.contains(key) ? "=on" : "=off")
                        })
                    }.keyboardShortcut(.defaultAction).disabled(changed.isEmpty)
                }
            }.disabled(busy).padding(.horizontal, 24).padding(.vertical, 15)
        }.frame(width: 500, height: height)
        .onAppear { run([]) }
        .interactiveDismissDisabled(busy)
    }

    private func run(_ changes: [String], renew: Bool = false, adjust: Bool = false) {
        guard !busy else { return }
        busy = true
        authorizing = renew
        issue = nil
        let url = Self.tool
        Task {
            defer { busy = false }
            do {
                let response = try await Task.detached(priority: .userInitiated) {
                    func invoke(_ args: [String]) throws -> Data {
                        let job = Process(), pipe = Pipe()
                        job.executableURL = url
                        job.arguments = args
                        job.standardOutput = pipe
                        job.standardError = args.first == "renew" ? pipe.fileHandleForWriting : FileHandle.nullDevice
                        job.environment = ["HOME": FileManager.default.homeDirectoryForCurrentUser.path,
                                           "LANG": "en_US.UTF-8", "PATH": "/usr/bin:/bin"]
                        try job.run()
                        let bytes = try pipe.fileHandleForReading.readToEnd() ?? Data()
                        job.waitUntilExit()
                        if job.terminationStatus == 2 { throw SayverSelectionError.busy }
                        guard job.terminationStatus == 0 else { throw SayverSelectionError(result: bytes) }
                        return bytes
                    }
                    if renew { _ = try invoke(adjust ? ["renew", "--access", "all"] : ["renew"]) }
                    let bytes = try invoke(["options", "--groups"] + changes)
                    let channels = try JSONDecoder().decode([SayverChannel].self, from: bytes)
                    let status = try? JSONDecoder().decode(SayverConnectionHealth.self, from: invoke(["status"]))
                    return (channels, status)
                }.value
                (saved, health) = response
                selected = savedIDs
                applied = !changes.isEmpty
            } catch {
                issue = (error as? SayverSelectionError ?? .unavailable).localizedDescription
            }
        }
    }
}

#if SAYVER_STANDALONE
@main
struct SayverSettingsApp: App {
    var body: some Scene {
        Window(String(localized: "Sayver 同步设置"), id: "settings") {
            SayverSyncSettings { NSApp.terminate(nil) }
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }.windowResizability(.contentSize)
    }
}
#endif
