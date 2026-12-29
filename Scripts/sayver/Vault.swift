// Keep the rotating grant out of launchd arguments, environment and files.
import Foundation
import Security

@main
struct Vault {
    static func main() {
        guard CommandLine.arguments.count == 2 else { exit(64) }
        SecKeychainSetUserInteractionAllowed(false)
        let key: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.personos.sayver.mcp",
            kSecAttrAccount as String: "read-only",
        ]
        let status: OSStatus
        switch CommandLine.arguments[1] {
        case "load":
            var result: CFTypeRef?
            var query = key
            query[kSecReturnData as String] = true
            status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let data = result as? Data {
                FileHandle.standardOutput.write(data)
            }
        case "store":
            let data = FileHandle.standardInput.readDataToEndOfFile()
            guard !data.isEmpty, data.count <= 16384 else { exit(65) }
            let attrs = [kSecValueData as String: data]
            let update = SecItemUpdate(key as CFDictionary, attrs as CFDictionary)
            if update == errSecItemNotFound {
                status = SecItemAdd(key.merging(attrs) { _, value in value } as CFDictionary, nil)
            } else {
                status = update
            }
        case "remove":
            status = SecItemDelete(key as CFDictionary)
        default:
            exit(64)
        }
        if status == errSecItemNotFound { exit(2) }
        if status != errSecSuccess { exit(1) }
    }
}
