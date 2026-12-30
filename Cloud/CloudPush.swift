import CryptoKit
import Foundation

extension CloudAccount {
    var pushScope: String? {
        guard let userID, !userID.isEmpty else { return nil }
        let identity = "personos.approval.v1\n" + server + "\n" + userID
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// A server can accept a registration without being configured to send notifications.
struct CloudPushStatus: Equatable, Sendable {
    let registered, available: Bool
    let reason: String
    var summary: String {
        guard registered else { return String(localized: "此设备尚未登记云端通知。") }
        guard available else {
            if reason == "not_configured" { return String(localized: "此设备已登记，云服务尚未配置 Apple 推送。") }
            if reason == "storage_unavailable" { return String(localized: "云端通知暂不可用，请稍后重试。") }
            return String(localized: "此设备已登记，请检查云服务的 Apple 推送配置。")
        }
        return String(localized: "此设备已登记，云端推送服务可用。")
    }
}

/// No APNs token or login secret is persisted. A replacement login can revoke a previous
/// registration, but never inherits permission to send a token to that account.
struct CloudPushBinding: Codable, Equatable, Sendable {
    let scope: String
    var device = UUID()
    var principal: String?
    var deviceID: String { "personos-ios-" + device.uuidString.lowercased() }

    private static func location(_ scope: String) throws -> URL {
        guard scope.utf8.count == 64, scope.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw CloudFailure.malformed
        }
        let folder: URL
        if let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"] {
            folder = URL(fileURLWithPath: home).appendingPathComponent("Push")
        } else {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            folder = base.appendingPathComponent("PersonOS/CloudPush")
        }
        return folder.appendingPathComponent(scope + ".plist")
    }

    static func load(_ scope: String) throws -> Self? {
        let file = try location(scope)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let saved = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard saved.scope == scope else { throw CloudFailure.malformed }
        return saved
    }

    func save() throws {
        let file = try Self.location(scope)
        var folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        let data = try PropertyListEncoder().encode(self)
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }

    func forgetIfCurrent() throws {
        if try Self.load(scope) == self { try FileManager.default.removeItem(at: Self.location(scope)) }
    }
}

extension CloudAPI {
    private static let pushTopic = "com.galapand.personos.context"
    private static let pushPath = "/api/owner/devices/push"

    func registerPush(_ device: CloudPushBinding, token: String, sandbox: Bool) async throws -> CloudPushStatus {
        struct Registration: Decodable { let registered, pushAvailable: Bool; let reason: String }
        guard (32...1024).contains(token.utf8.count), token.utf8.count.isMultiple(of: 2),
              token.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw CloudFailure.input(String(localized: "推送令牌格式无效，请重新登记。"))
        }
        let registration = try await read(Self.pushPath, Registration.self, method: "POST", body: [
            "deviceId": device.deviceID, "apnsToken": token.lowercased(),
            "environment": sandbox ? "sandbox" : "production", "bundleId": Self.pushTopic
        ])
        guard registration.registered else { throw CloudFailure.malformed }
        return CloudPushStatus(registered: true, available: registration.pushAvailable, reason: registration.reason)
    }

    func pushStatus(_ device: CloudPushBinding?) async throws -> CloudPushStatus {
        struct Status: Decodable {
            struct Device: Decodable { let deviceId, bundleId: String; let remoteNotifications: Bool }
            let available: Bool
            let reason: String
            let devices: [Device]
        }
        let status = try await read("/api/owner/push/status", Status.self)
        let registered = status.devices.contains {
            $0.deviceId == device?.deviceID && $0.bundleId == Self.pushTopic && $0.remoteNotifications
        }
        return CloudPushStatus(registered: registered, available: status.available, reason: status.reason)
    }

    func unregisterPush(_ device: CloudPushBinding) async throws {
        struct Receipt: Decodable { let unregistered: Bool }
        let receipt = try await read(Self.pushPath + "/" + device.deviceID, Receipt.self, method: "DELETE")
        guard receipt.unregistered else { throw CloudFailure.malformed }
    }
}
