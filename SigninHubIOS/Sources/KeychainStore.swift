import Foundation
import Security

/// 账号表（含 accessToken）落在 Keychain，不走 UserDefaults。
enum KeychainStore {
    private static let service = "com.signhub.ios"

    /// 兜底键前缀：未签名的包（TrollStore 直装、CODE_SIGNING_ALLOWED=NO）没有
    /// application-identifier entitlement，Keychain 的 SecItemAdd 会返回
    /// errSecMissingEntitlement(-34018)。不兜底的话账号写不进去 —— 表现就是
    /// 「登录完自动关掉了，但账号不见了」。
    private static func fallbackKey(_ key: String) -> String { "shb.kc." + key }

    static func set(_ data: Data, for key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecSuccess {
            UserDefaults.standard.removeObject(forKey: fallbackKey(key))
        } else {
            UserDefaults.standard.set(data, forKey: fallbackKey(key))
        }
    }

    static func get(_ key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data {
            return data
        }
        // Keychain 不可用（未签名包）时读兜底
        return UserDefaults.standard.data(forKey: fallbackKey(key))
    }

    static func remove(_ key: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(query as CFDictionary)
        UserDefaults.standard.removeObject(forKey: fallbackKey(key))
    }
}
