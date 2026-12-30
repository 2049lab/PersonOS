import CryptoKit
import Foundation
import Security

/// The isolated Mac home has its own short-lived login and never reads the user's Keychain.
final class CloudKeychain {
    private let isolated = ProcessInfo.processInfo.environment["PERSONOS_HOME"] != nil
    private let enabled = "personos.cloud.signedIn"
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.personos.local.cloud",
        kSecAttrAccount as String: "owner"
    ]

    func restore() throws -> CloudAccount? {
        guard !isolated, UserDefaults.standard.bool(forKey: enabled) else { return nil }
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw CloudFailure.credentials }
        let account = try JSONDecoder().decode(CloudAccount.self, from: data)
        _ = try CloudAPI(account)
        return account
    }

    func persist(_ account: CloudAccount?) throws {
        guard !isolated else { return }
        guard let account else {
            UserDefaults.standard.removeObject(forKey: enabled)
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw CloudFailure.credentials }
            return
        }
        var attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(account)]
        #if os(iOS)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        #endif
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw CloudFailure.credentials }
        UserDefaults.standard.set(true, forKey: enabled)
    }
}

/// Only the original bytes signed by the device are sent back to the server.
struct CloudChallenge: Decodable {
    let challengeId: String
    let payload: Data
    let expiresAt: Double

    func validate(principal: String, purpose: String) throws -> [String: Any] {
        guard !challengeId.isEmpty, expiresAt > Date().timeIntervalSince1970, payload.count <= 65536,
              let value = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
              value["protocol"] as? String == "context-device-confirmation-v1",
              value["id"] as? String == challengeId, value["purpose"] as? String == purpose,
              value["principalId"] as? String == principal, value["expiresAt"] as? Double == expiresAt,
              let device = value["deviceId"] as? String, !device.isEmpty else {
            throw CloudFailure.malformed
        }
        return value
    }

    func checkApproval(account: CloudAccount, device: String, request: CloudReadRequest,
                       ids: [String]) throws {
        let value = try validate(principal: account.principal, purpose: "approve")
        guard value["deviceId"] as? String == device, value["deviceSource"] as? String == "legacy",
              value["requestId"] as? String == request.id, value["decision"] as? String == "allow",
              value["operation"] as? String == "read", value["duration"] as? String == "once",
              value["sessionScope"] == nil, value["agentPrincipalId"] as? String == request.principalId,
              value["sessionId"] as? String == request.sessionId, !ids.isEmpty,
              value["allowedIds"] as? [String] == ids.sorted(),
              let versions = value["versions"] as? [String: String],
              Set(versions.keys) == Set(ids), versions.values.allSatisfy({ $0.count == 64 }) else {
            throw CloudFailure.malformed
        }
    }

    func proof(signedBy key: SecureEnclave.P256.Signing.PrivateKey) throws -> [String: String] {
        ["challengeId": challengeId, "signature": try key.signature(for: payload).derRepresentation.base64EncodedString()]
    }
}

struct CloudDevice: Codable, Equatable {
    let id: String
    private let wrappedKey: Data

    static var supported: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return SecureEnclave.isAvailable
        #endif
    }

    static func enroll(_ account: CloudAccount, password: String) async throws -> Self {
        guard supported, let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, [.privateKeyUsage], nil
        ) else { throw CloudFailure.input(String(localized: "此设备无法登记安全密钥。")) }
        #if os(macOS)
        let label = "PersonOS · Mac"
        #else
        let label = "PersonOS · iPhone"
        #endif
        let api = try CloudAPI(account)
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
        let publicKey = key.publicKey.x963Representation.base64EncodedString()
        let challenge = try await api.read("/api/device-confirmation/challenge", CloudChallenge.self, method: "POST",
                                           body: ["deviceName": label, "publicKey": publicKey, "current_password": password])
        let value = try challenge.validate(principal: account.principal, purpose: "register")
        guard value["publicKey"] as? String == publicKey, value["deviceName"] as? String == label,
              let id = value["deviceId"] as? String else { throw CloudFailure.malformed }
        struct Registration: Decodable { let deviceId: String }
        try Task.checkCancellation()
        let registration = try await api.read("/api/device-confirmation/register", Registration.self, method: "POST",
                                              body: challenge.proof(signedBy: key))
        guard registration.deviceId == id else { throw CloudFailure.malformed }
        return Self(id: id, wrappedKey: key.dataRepresentation)
    }

    func approval(_ account: CloudAccount, request: CloudReadRequest, ids: [String]) async throws -> [String: String] {
        let api = try CloudAPI(account)
        let challenge = try await api.read("/api/requests/\(CloudAPI.identifier(request.id))/confirmation",
                                           CloudChallenge.self, method: "POST",
                                           body: ["deviceId": id, "allowedIds": ids, "duration": "once"])
        try challenge.checkApproval(account: account, device: id, request: request, ids: ids)
        try Task.checkCancellation()
        let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: wrappedKey)
        return try challenge.proof(signedBy: key)
    }
}

/// The two spaces use different directories and Keychain services. Each file is owner-bound.
struct SealedLocalFile {
    let folder: URL
    let owner: String
    let key: SymmetricKey

    static func open(folder: URL, owner: String, service: String) throws -> Self {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: owner
        ]
        var query = item
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let key: SymmetricKey
        if status == errSecItemNotFound {
            guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(owner + ".bin").path)
            else { throw CloudFailure.credentials }
            key = SymmetricKey(size: .bits256)
            var add = item
            add[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            #if os(iOS)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            #endif
            guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { throw CloudFailure.credentials }
        } else {
            guard status == errSecSuccess, let bytes = result as? Data, bytes.count == 32
            else { throw CloudFailure.credentials }
            key = SymmetricKey(data: bytes)
        }
        return Self(folder: folder, owner: owner, key: key)
    }

    private var file: URL { folder.appendingPathComponent(owner + ".bin") }

    func decode<T: Decodable>(_ type: T.Type) throws -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let plain = try AES.GCM.open(box, using: key, authenticating: Data(owner.utf8))
        return try PropertyListDecoder().decode(type, from: plain)
    }

    func save<T: Encodable>(_ state: T) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var location = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try location.setResourceValues(values)
        let plain = try PropertyListEncoder().encode(state)
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data(owner.utf8))
        guard let data = box.combined else { throw CloudFailure.credentials }
        #if os(iOS)
        try data.write(to: file, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: file, options: .atomic)
        #endif
    }
}

extension SealedLocalFile {
    static func drafts(for account: CloudAccount) throws -> Self {
        guard let user = account.userID, !user.isEmpty else {
            throw CloudFailure.input(String(localized: "请重新登录后使用离线草稿。"))
        }
        let identity = account.server + "/" + user
        let owner = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        if let home = ProcessInfo.processInfo.environment["PERSONOS_HOME"] {
            // The isolated runtime has no Keychain. Keep the test draft confined to this login.
            let key = SymmetricKey(data: SHA256.hash(data: Data(account.token.utf8)))
            return Self(folder: URL(fileURLWithPath: home).appendingPathComponent("Drafts"), owner: owner, key: key)
        }
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return try Self.open(folder: base.appendingPathComponent("PersonOS/CloudDrafts"),
                             owner: owner, service: "com.personos.local.cloud-drafts")
    }
}
