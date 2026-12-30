import SwiftUI

/// Only the view models are stand-ins. Unexpected service calls must fail the test.
@MainActor final class LocalAccess: ObservableObject {
    let phone = MacPhoneLink()
    let personalHost = PersonalHostGateway()
    enum Style { case notification, island }
    @Published var reminderStyle = Style.island
    @Published var enabled = true
    var issue = ""
    var identities: [AgentIdentity] = []
    var grants: [LinkedGrant] = []
    func setReminderStyle(_ value: Style) { reminderStyle = value }
    func setEnabled(_ value: Bool) { enabled = value }
    func start() { fatalError() }
    func removeIdentity(id: String) throws { fatalError() }
    func createIdentity(name: String) async throws -> String { fatalError() }
    func revokeGrant(id: String) throws { fatalError() }
}
enum ContextScope: String { case note; var settingsTitle: String { rawValue } }
struct LinkFailure: Error { let reason: String; init(_ text: String) { reason = text } }
final class PersonalHostGateway: ObservableObject {
    struct Peer { let name: String }
    var config: (upstream: Peer?, hosting: Bool) = (nil, false)
    var presenting = false
}
final class MacPhoneLink: ObservableObject {
    var paired = false, online = false, busy = false
    var code: String?
    var issue = ""
    let relay = RelayHost()
    func resume() { fatalError() }
    func revoke() throws { fatalError() }
    func beginPairing() async { fatalError() }
    func cancelPairing() { fatalError() }
    func disableRemote() throws { fatalError() }
    func enableRemote(server: String, invitation: String) async throws { fatalError() }
}
enum LinkRelay { static func origin(_ value: String) throws -> String { fatalError() } }
final class RelayHost: ObservableObject {
    struct Endpoint { let server: String }
    var endpoint: Endpoint?
    var push = "", issue = ""
    var online = false
}
final class PersonCloud: ObservableObject {
    var offersHostedLibrary = false, signedIn = false
    var username = ""
}
final class PersonAppleSync: ObservableObject { var status = String(localized: "未开启") }
struct PersonCloudView: View { let cloud: PersonCloud; var body: some View { EmptyView() } }
struct PersonAppleSyncView: View { let sync: PersonAppleSync; var body: some View { EmptyView() } }

@main @MainActor enum AccessPreferencesCheck {
    static func main() async throws {
        let language = LocalizationProbe.language()
        LocalizationProbe.verify(String(localized: "接入 AI 客户端"), english: language == "en")
        NSApplication.shared.setActivationPolicy(.prohibited)
        let access = LocalAccess(), cloud = PersonCloud(), apple = PersonAppleSync()
        let detail = AccessSettings(access: access, cloud: cloud, apple: apple)
        let plain = try await check(detail, language + "-plain")
        let reminder = try await check(POSFormGroup { ApprovalStyleRow(access: access) }, language + "-reminder")
        precondition(reminder == POS.posSizeRow + 2 * POS.posSpace24)
        precondition(access.reminderStyle == .notification)

        let long = String(repeating: language == "en" ? "W" : "宽", count: 40)
        let identity = AgentIdentity(id: "0000BBBB-ACCC-4F99-ABCD-1234567890AB", name: long)
        access.identities = [identity]
        access.grants = [LinkedGrant(id: "1", identity: identity.label, purpose: "Example",
            query: String(repeating: "abc", count: 36), scope: "Notes",
            expires: Date().timeIntervalSince1970 + 1340, count: 4, limit: 8, tag: nil)]
        access.issue = String(localized: "无法读取 AI 凭据，请检查钥匙串。")
        access.personalHost.config.upstream = .init(name: long)
        access.phone.paired = true
        access.phone.issue = String(localized: "Mac 主机名已变化，局域网连接需重新配对。")
        access.phone.relay.endpoint = .init(server: "https://example.invalid/" + long)
        cloud.offersHostedLibrary = true
        cloud.signedIn = true
        cloud.username = long
        apple.status = long
        let dense = try await check(detail, language + "-dense")
        precondition(dense > plain + 4 * POS.posSizeRow)

        for vscode in [false, true] {
            let script = URL(fileURLWithPath: "/Example Folder/local.py")
            let text = try MCPSetup.configuration(script: script, vscode: vscode, identity: identity)
            let json = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: [String: [String: Any]]]
            let server = json?[vscode ? "servers" : "mcpServers"]?["personos_local"]
            precondition(server?["args"] as? [String] == ["-IB", script.path, "mcp", "--credential-env", identity.variable])
            precondition(!text.contains(long) && !text.contains(identity.id))
        }
        _ = try await check(AgentClientSetup(access: access), language + "-client", sheet: true)
        print("PASS \(language) · 480 pt access preferences, alerts, credentials, client setup and preview")
    }

    /// Use the same inset as POSSplitView. Ask the content for its size before imposing a window frame.
    static func check<V: View>(_ content: V, _ name: String, sheet: Bool = false) async throws -> CGFloat {
        let controller = NSHostingController(rootView: content.padding(sheet ? 0 : POS.posSpace24)
            .background(POS.posSurfacePaper).environment(\.colorScheme, .light))
        controller.sizingOptions = []
        let proposal = CGSize(width: 480, height: 2500)
        let size = controller.sizeThatFits(in: proposal)
        precondition(size.width <= proposal.width && size.height > 0 && size.height < proposal.height, name)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = controller.view
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(150))

        func capture(_ suffix: String = "") throws {
            let view = controller.view
            view.layoutSubtreeIfNeeded()
            precondition(view.bounds.width == size.width && view.bounds.height < proposal.height)
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { LocalizationProbe.fail(name) }
            view.cacheDisplay(in: view.bounds, to: rep)
            let path = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name + suffix + ".png")
            try rep.representation(using: .png, properties: [:])!.write(to: path)
        }
        func click(_ x: CGFloat, _ top: CGFloat) async throws {
            let point = NSPoint(x: x, y: controller.view.bounds.height - top)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!)
            }
            try await Task.sleep(for: .milliseconds(320))
            let next = controller.sizeThatFits(in: proposal)
            precondition(next.width <= proposal.width)
            window.setContentSize(next)
            try await Task.sleep(for: .milliseconds(50))
        }
        try capture()
        if name.hasSuffix("-reminder") {
            try await click(392, size.height / 2)
        } else if sheet {
            try await click(64, 94)
            try capture("-mcp")
            let height = controller.view.bounds.height
            try await click(56, height - 40)
            try capture("-preview")
            precondition(controller.view.bounds.height > height)
            try await click(224, 94)
            try capture("-a2a")
            precondition(controller.view.bounds.height < height)
        }
        return size.height
    }
}
