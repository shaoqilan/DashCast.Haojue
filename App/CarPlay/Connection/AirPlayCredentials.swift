import Foundation
import CryptoKit
import Security

/// Wi-Fi 密码只保留在本设备；重启后首次解锁即可供后台自动化使用。
enum WiFiCredentials {
    /// 注入钥匙串边界便于验证锁定、迁移和重试，不在测试中接触真实凭据。
    struct Access {
        let read: ([String: Any]) -> (OSStatus, [String: Any]?)
        let update: ([String: Any], [String: Any]) -> OSStatus
        let add: ([String: Any]) -> OSStatus
        let delete: ([String: Any]) -> OSStatus
        static let system = Access(read: { query in
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            return (status, result as? [String: Any])
        }, update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
           add: { SecItemAdd($0 as CFDictionary, nil) }, delete: { SecItemDelete($0 as CFDictionary) })
    }
    private static func query(_ ssid: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.tds.carkit.wifi",
         kSecAttrAccount as String: ssid]
    }
    static func password(for ssid: String, access: Access = .system) throws -> String? {
        guard !ssid.isEmpty else { return nil }
        var lookup = query(ssid)
        lookup[kSecReturnData as String] = true; lookup[kSecReturnAttributes as String] = true
        let (status, record) = access.read(lookup)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let record, let data = record[kSecValueData as String] as? Data,
              let password = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode))
        }
        if record[kSecAttrAccessible as String] as? String != kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String {
            // 旧凭据只有在成功读取后才迁移；锁屏读不到时保留原记录，等待解锁后重试。
            let migrated = access.update(query(ssid), [kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly])
            guard migrated == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(migrated)) }
        }
        return password
    }
    static func save(_ password: String, for ssid: String, access: Access = .system) throws {
        let attributes: [String: Any] = [kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = access.update(query(ssid), attributes)
        if status == errSecItemNotFound {
            status = access.add(query(ssid).merging(attributes) { _, value in value })
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    static func forget(_ ssid: String, access: Access = .system) throws {
        let status = access.delete(query(ssid))
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
    /// 只记录系统错误码，不输出密码、网络名称或钥匙串记录。
    static func readFailureDescription(_ error: Error) -> String {
        let code = (error as NSError).code
        if code == Int(errSecInteractionNotAllowed) || code == Int(errSecNotAvailable) {
            return "Wi-Fi 凭据暂不可访问（Keychain OSStatus=\(code)）。请解锁手机并打开 App 一次后重试；旧版本凭据需要解锁后迁移，手机重启后也需先解锁一次。"
        }
        return "读取 Wi-Fi 凭据失败（Keychain OSStatus=\(code)），请在解锁状态检查已保存配置和应用签名的钥匙串权限。"
    }
}

/// Persistent receiver key, independent of the accessory certificate identity.
final class AirPlayCredentials {
    let signingKey: Curve25519.Signing.PrivateKey
    let identifier: String
    private func pairingQuery(_ identifier: String) -> [String: Any] {
        let account = SHA256.hash(data: Data(identifier.utf8)).map { String(format: "%02x", $0) }.joined()
        return [kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "local.tds.carkit.controllers", kSecAttrAccount as String: account]
    }
    func controller(_ identifier: String) throws -> Curve25519.Signing.PublicKey? {
        var query = pairingQuery(identifier); query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return try Curve25519.Signing.PublicKey(rawRepresentation: data)
    }
    func saveController(_ identifier: String, key: Data) throws {
        if let existing = try controller(identifier) {
            guard existing.rawRepresentation == key else { throw ProtocolError.malformed("paired controller key changed") }
            return
        }
        var item = pairingQuery(identifier); item[kSecValueData as String] = key
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
    init() throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.tds.carkit.airplay", kSecAttrAccount as String: "identity"]
        var lookup = query; lookup[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecSuccess, let data = result as? Data {
            let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
            guard let key = values?["key"] as? Data, let id = values?["id"] as? String else { throw ProtocolError.malformed("stored AirPlay identity") }
            signingKey = try Curve25519.Signing.PrivateKey(rawRepresentation: key); identifier = id
        } else if status == errSecItemNotFound {
            signingKey = Curve25519.Signing.PrivateKey(); identifier = UUID().uuidString
            let data = try PropertyListSerialization.data(fromPropertyList: ["key": signingKey.rawRepresentation, "id": identifier], format: .binary, options: 0)
            var item = query; item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let stored = SecItemAdd(item as CFDictionary, nil)
            guard stored == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(stored)) }
        } else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}


/// 仅重置本应用偏好和明确归属本应用的钥匙串记录，不操作 Documents 文件。
enum AppPreferencesReset {
    static func perform(defaults: UserDefaults = .standard,
                        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                        access: WiFiCredentials.Access = .system) throws {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else {
            throw NSError(domain: "DashCast.Reset", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "无法确定应用配置范围，未执行重置。"])
        }
        for service in ["local.tds.carkit.wifi", "local.tds.carkit.controllers", "local.tds.carkit.airplay"] {
            let status = access.delete([kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: service])
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
        defaults.removePersistentDomain(forName: bundleIdentifier)
    }
}
