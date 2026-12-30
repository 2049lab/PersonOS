import AppKit
import SwiftUI

/// The Mac collector, independent of the legacy chat connection, owns the persistent selection.
private struct SayverChannel: Identifiable, Decodable, Sendable {
    let id, title, detail: String
    let extra: Bool?
    let available, enabled: Bool
    let children: [SayverChannel]?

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
        if error == "grant-expired" { return "授权已到期，同步已暂停" }
        guard let raw = grantExpires, error != "disconnected" else { return nil }
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let expiry = parser.date(from: raw) else { return nil }
        if expiry.timeIntervalSinceNow <= 0 { return "授权已到期，同步已暂停" }
        guard expiry.timeIntervalSinceNow < 86400 else { return nil }
        let label = expiry.formatted(.dateTime.month().day().hour().minute())
        return "授权将于" + label + "到期"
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
        case .busy: "正在同步，请稍后重试。"
        case .interrupted: "授权未完成，请重新扫码。"
        case .wrongAccount: "账号不匹配，请用原账号扫码。"
        case .registration: "连接已失效，原资料已保留。"
        case .unavailable: "无法更新同步设置，请检查本机同步状态。"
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
        if needsConsent { return changed.isEmpty ? "部分内容未获授权" : "未获授权的内容会暂停同步" }
        if !changed.isEmpty { return "有未保存的更改" }
        if applied { return "已保存" }
        return selected.isEmpty ? "已关闭全部同步" : "同步间隔 15 分钟"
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
        .accessibilityValue(Text(expanded == key ? "已展开" : "已折叠"))
    }

    private func channel(_ row: SayverChannel, nested: Bool = false) -> some View {
        let count = row.items.filter { selected.contains($0.id) }.count
        let partial = count > 0 && count < row.items.count
        let children = row.children ?? []
        let selectedNames = children.filter { selected.contains($0.id) }.map(\.title)
        let summary = partial ? "已选 " + selectedNames.joined(separator: "、") : children.map(\.title).joined(separator: "、")
        return HStack(spacing: 12) {
            if children.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title)
                    Text(row.available ? row.detail : row.detail + " · 需授权")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            } else {
                heading(row.title, key: row.id, subtitle: row.available ? summary : summary + " · 需授权")
            }
            Toggle(row.title, isOn: selection(row))
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
                .accessibilityLabel(Text(partial ? row.title + "，部分开启" : row.title))
                .accessibilityHint(Text(children.isEmpty ? row.detail : "统一切换组内各项"))
        }
        .padding(.leading, nested ? 22 : (children.isEmpty ? 16 : 0))
        .padding(.vertical, 2)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Sayver 同步").font(.title2.bold())
                Spacer()
                Text("正式环境 · 这台 Mac").font(.callout).foregroundStyle(.secondary)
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
                        heading("更多设置", key: "more")
                        if expanded == "more" {
                            ForEach(saved.filter { $0.extra == true }) { row in
                                channel(row, nested: true)
                            }
                        }
                    }
                }
            }.formStyle(.grouped).disabled(busy)
            Text(renewal != nil
                 ? "用原账号扫码续期，保留本机的同步选择。续期不会扩大已有权限。"
                 : needsConsent && changed.isEmpty
                 ? "部分内容尚未获准，其他项目照常同步。调整授权会请求全部读取权限，可在手机上缩小范围。如需更新登记，原连接会暂停。"
                 : "开关只控制这台 Mac 的同步。关闭后，对应内容会从资料库和时间线移出，重新开启可恢复。Sayver 中的原件和授权不变。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 24).padding(.bottom, 14)
            Divider()
            HStack {
                if busy {
                    ProgressView().controlSize(.small)
                    if authorizing { Text("请扫码授权，完成后将自动同步。").font(.callout) }
                }
                else if let issue {
                    Text(issue).foregroundStyle(.orange).font(.callout)
                    if saved.isEmpty { Button("重试") { run([]) } }
                } else if !saved.isEmpty {
                    Text(status).foregroundStyle(.secondary)
                }
                Spacer()
                Button(changed.isEmpty ? "完成" : "取消", action: close).keyboardShortcut(.cancelAction)
                if renewal != nil {
                    Button("扫码续期") { run([], renew: true) }
                } else if changed.isEmpty && needsConsent {
                    Button("调整授权") { run([], renew: true, adjust: true) }
                } else {
                    Button("应用更改") {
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
        Window("Sayver 同步设置", id: "settings") {
            SayverSyncSettings { NSApp.terminate(nil) }
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }.windowResizability(.contentSize)
    }
}
#endif
