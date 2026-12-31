import AppKit
import SwiftUI

/// Opening the sheet starts sign-in. Only the explicit confirmation below can start collection.
struct HubBrowserSetup: View {
    let item: HubEntry
    @ObservedObject var hub: HubStore
    let authorize: (@escaping HubBrowserLogin.Present) async throws -> HubBrowserLogin.Grant
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var manual = false
    @State private var attempt = 0
    @State private var phase = Phase.starting

    private enum Phase {
        case starting, waiting(URL), ready(HubBrowserLogin.Grant), failed(String)
    }

    var body: some View {
        if manual {
            SnapshotSetup(item: item, hub: hub)
        } else {
            VStack(alignment: .leading, spacing: POS.posSpace20) {
                HStack(spacing: POS.posSpace12) {
                    item.snapshotIcon(size: POS.posSpace40)
                    Text(String(localized: "连接 \(item.displayName)")).font(.posPage)
                }
                switch phase {
                case .starting:
                    progress(String(localized: "正在打开授权页…"))
                case .waiting:
                    progress(String(localized: "请在浏览器中登录并授权。完成后会自动返回。"))
                case .ready:
                    HubSheetContent(limit: 360) {
                        HubCollectionPreview(item: item, browserGrant: true)
                    }
                case .failed(let message):
                    Text(message).foregroundStyle(POS.posTextDanger).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: POS.posSpace12) {
                    if case .ready = phase {
                        Text(String(localized: "已授权")).foregroundStyle(POS.posTextSuccess)
                    } else {
                        Button(String(localized: "手动连接")) { manual = true }
                            .buttonStyle(.plain).foregroundStyle(Color.iris)
                    }
                    Spacer()
                    Button(String(localized: "取消")) { dismiss() }.buttonStyle(POSChoice()).keyboardShortcut(.cancelAction)
                    switch phase {
                    case .starting: EmptyView()
                    case .waiting(let link):
                        Button(String(localized: "打开浏览器")) { openURL(link) }.buttonStyle(POSChoice(primary: true))
                    case .ready(let credentials):
                        Button(String(localized: "允许采集")) {
                            hub.connectSnapshot(item, options: [:], credentials: credentials)
                            if hub.issue.isEmpty { dismiss() } else { phase = .failed(hub.issue) }
                        }.buttonStyle(POSChoice(primary: true)).disabled(hub.busy)
                    case .failed:
                        Button(String(localized: "重试")) { attempt += 1 }.buttonStyle(POSChoice(primary: true))
                    }
                }.font(.posControl)
            }
            .padding(POS.posSpace24).frame(width: 464).font(.posReading).foregroundStyle(Color.ink)
            .background(Color.white)
            .task(id: attempt) {
                phase = .starting
                do {
                    let credentials = try await authorize { url in
                        guard !Task.isCancelled, !manual else { return }
                        phase = .waiting(url)
                        openURL(url)
                    }
                    try Task.checkCancellation()
                    guard !manual else { return }
                    phase = .ready(credentials)
                    NSApp.activate()
                } catch {
                    guard !Task.isCancelled, !manual else { return }
                    phase = .failed((error as? LocalFailure)?.message ?? String(localized: "未能验证授权，请检查网络后重试。"))
                }
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: POS.posSpace12) {
            ProgressView().controlSize(.small)
            Text(text).fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.hint)
        }
    }
}
