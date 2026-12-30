import AVFoundation
import SwiftUI
import VisionKit

struct DeviceSettings: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(PhoneSession.self) private var session
    @EnvironmentObject private var cloud: PersonCloud
    @EnvironmentObject private var push: ApprovalPush
    @EnvironmentObject private var appleSync: PersonAppleSync
    @State private var showingAppleSync = false
    let lock: () -> Void
    @State private var pairing = false
    @State private var addingMac = false
    @State private var showingCloud = false
    @State private var removing = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if let mac = session.mac {
                        Label(mac.name, systemImage: "macbook")
                        Toggle("自动同步手记", isOn: Binding(get: { session.syncsNotes }, set: { enabled in
                            do { try session.setJournalSync(enabled) }
                            catch { message = error.localizedDescription }
                        }))
                        if session.syncsNotes {
                            Text("新手记、编辑、删除和恢复会在两端同步。附件留在原设备，最近删除保留 30 天。")
                                .font(.footnote).foregroundStyle(.secondary)
                            if session.pendingJournals > 0 {
                                Label("\(session.pendingJournals) 条手记待同步", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.subheadline)
                            }
                            if session.journalProblem != nil {
                                Text("手记暂未连上 Mac，恢复后会自动重试。").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        if let failure = session.connectionError {
                            LabeledContent("当前连接", value: session.journalContact && session.syncsNotes ? "手记已连接" : "未连接")
                            Text(failure).font(.subheadline).foregroundStyle(.secondary)
                            Button("重新连接") { Task { await session.refresh() } }
                        } else if let date = session.lastContact {
                            LabeledContent("当前连接", value: session.viaRelay ? "跨网络中继" : session.viaPrivateHost ? "专网直连" : "局域网直连")
                            LabeledContent("最近连接") {
                                Text(date, style: .time).monospacedDigit()
                            }
                        } else {
                            ProgressView("正在连接")
                        }
                    }
                    if let failure = session.pairingError { Text(failure).foregroundStyle(.secondary) }
                    if session.mac != nil || session.pairingError != nil {
                        Button("解除配对", role: .destructive) { removing = true }.disabled(busy)
                    } else {
                        Button { message = nil; pairing = true } label: {
                            Label("连接 Mac", systemImage: "qrcode.viewfinder")
                        }.tint(.primary)
                    }
                    if let message { Text(message).font(.subheadline).foregroundStyle(.secondary) }
                } header: {
                    PhoneSectionTitle(text: "Mac")
                }
                Section {
                    NavigationLink {
                        HealthSettings(connection: session.health)
                    } label: {
                        LabeledContent {
                            Text(session.health.progress.enabled.isEmpty ? "未连接" : "已连接")
                        } label: { Label("Apple 健康", systemImage: "heart") }
                    }
                }
                if let mac = session.mac {
                    Section {
                        Button { addingMac = true } label: {
                            Label("批准新 Mac 接入", systemImage: "qrcode.viewfinder")
                        }.tint(.primary)
                    } footer: {
                        Text("需要在已连接的 Mac 上开启个人主机和手机审批。")
                    }
                    PushSettings(mac: mac)
                    PhoneRouteSettings()
                    PhoneGrantSettings()
                }
                Section {
                    Button { showingAppleSync = true } label: {
                        HStack {
                            Label("iCloud", systemImage: "icloud")
                            Spacer()
                            Text(appleSync.status).foregroundStyle(.secondary)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }.foregroundStyle(.primary)
                    if cloud.offersHostedLibrary {
                        Button { showingCloud = true } label: {
                            HStack {
                                Label("自建资料库", systemImage: "server.rack")
                                Spacer()
                                Text(cloud.signedIn ? cloud.username : "未登录").lineLimit(1).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }.foregroundStyle(.primary)
                    }
                } header: {
                    PhoneSectionTitle(text: "其他同步方式")
                } footer: {
                    Text("局域网配对无需 iCloud。仅同步你主动加入的文字。")
                        .font(.footnote)
                }
                .listSectionSeparator(.hidden, edges: .bottom)
                if cloud.signedIn { CloudPushSettings() }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Color.phoneCanvas)
            .navigationTitle("设备与设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("立即锁定", systemImage: "lock", action: lock).tint(.primary)
                }
            }
            .sheet(isPresented: $pairing) { PairingSheet() }
            .sheet(isPresented: $addingMac) { PairingSheet(addingMac: true) }
            .sheet(isPresented: $showingAppleSync) { PersonAppleSyncView(sync: appleSync) }
            .sheet(isPresented: $showingCloud) { PersonCloudView(cloud: cloud) }
            .confirmationDialog("解除与 Mac 的配对？本机手记会保留。", isPresented: $removing, titleVisibility: .visible) {
                Button("解除配对", role: .destructive) {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            if let mac = session.mac { await push.disable(mac) }
                            let revoked = try await session.unpair()
                            message = revoked ? nil : "本机配对已移除。Mac 未确认，请在电脑上撤销连接。"
                        } catch { message = error.localizedDescription }
                    }
                }
            }
        }
    }
}

struct PairingSheet: View {
    var addingMac = false
    @State private var request: ComputerRequest?
    @State private var browse = true
    @State private var collect = false
    @Environment(PhoneSession.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var scanning = false
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                if let request {
                    Section {
                        Toggle("浏览资料与提问", isOn: $browse)
                        Toggle("同步本机 AI 会话", isOn: $collect)
                    } header: {
                        Text("允许 \(request.name) 连接个人主机？")
                    } footer: {
                        Text("AI 读取仍需单独批准。同步来源需在新 Mac 上选择。")
                    }
                    Section {
                        Button("允许") {
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    try await session.allowComputer(request, browse: browse, collect: collect)
                                    dismiss()
                                } catch { self.error = error.localizedDescription }
                            }
                        }.disabled(!browse && !collect)
                        Button("拒绝", role: .destructive) { dismiss() }
                    }
                } else {
                Section {
                    if scanning {
                        CodeScanner(onCode: connect) { message in
                            scanning = false
                            error = message
                        }
                        .frame(height: 260).listRowInsets(EdgeInsets())
                    } else {
                        Button { Task { await openCamera() } } label: {
                            Label("扫描配对二维码", systemImage: "qrcode.viewfinder").frame(minHeight: 40)
                        }
                    }
                } header: {
                    Text(addingMac ? "扫描新 Mac 上的配对请求。仅批准你自己的电脑。" : "让两台设备连接同一网络，在 Mac 的 PersonOS 中打开配对二维码。")
                        .font(.subheadline).textCase(nil).padding(.bottom, 10)
                }
                Section("手动连接") {
                    SecureField("粘贴配对码", text: $code).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("连接") { connect(code) }.disabled(code.isEmpty)
                }
                }
                if busy { ProgressView("正在配对…") }
                if let error { Text(error).foregroundStyle(.secondary).font(.subheadline) }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .navigationTitle(addingMac ? "批准新 Mac" : "连接 Mac").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消", systemImage: "xmark") { dismiss() }.disabled(busy) }
            }
        }
    }

    private func openCamera() async {
        guard DataScannerViewController.isSupported else { error = "此设备无法扫码，请粘贴配对码。"; return }
        guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable else {
            error = "无法使用相机，请检查相机权限或粘贴配对码。"
            return
        }
        error = nil
        scanning = true
    }

    private func connect(_ value: String) {
        guard !busy else { return }
        scanning = false
        code = ""
        if addingMac {
            do { request = try ComputerRequest.parse(value); error = nil }
            catch { self.error = error.localizedDescription }
            return
        }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await session.pair(value); dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Delegate { Delegate(self) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false,
                                                isGuidanceEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() }
            catch { onFailure("未能开启相机，请重新扫码。") }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Delegate) {
        controller.stopScanning()
        controller.delegate = nil
    }

    @MainActor final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let parent: CodeScanner
        init(_ parent: CodeScanner) { self.parent = parent }

        func dataScanner(_ scanner: DataScannerViewController, didAdd added: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in added {
                guard let code = barcode.payloadStringValue else { continue }
                scanner.stopScanning()
                parent.onCode(code)
                break
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.onFailure("相机暂不可用，请重试。")
        }
    }
}
