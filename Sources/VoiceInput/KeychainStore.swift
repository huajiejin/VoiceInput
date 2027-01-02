import Foundation
import Security

/// API Key 只存在登录钥匙串里。
enum KeychainStore {
    private static let account = "api-key"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppInfo.bundleID,
            kSecAttrAccount as String: account,
        ]
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if status != errSecItemNotFound { AppInfo.logError(.keychainReadFailed, code: Int(status)) }
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// 空字符串表示删除。返回是否成功。
    @discardableResult
    static func write(_ value: String) -> Bool {
        if value.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "\(AppInfo.name) API Key"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status != errSecSuccess { AppInfo.logError(.keychainWriteFailed, code: Int(status)) }
        return status == errSecSuccess
    }
}
