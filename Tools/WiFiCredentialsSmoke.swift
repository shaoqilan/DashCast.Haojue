import Foundation
import Security

@main
enum WiFiCredentialsSmoke {
    static func main() throws {
        var record: [String: Any]?
        var locked = false
        var firstUnlock = true
        var updates = 0
        var denyUpdate = false
        let fixturePassword = "fixture-password-not-logged"
        let access = WiFiCredentials.Access(read: { query in
            precondition(query[kSecReturnData as String] as? Bool == true)
            precondition(query[kSecReturnAttributes as String] as? Bool == true)
            guard let record else { return (errSecItemNotFound, nil) }
            let legacy = record[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
            if !firstUnlock || (locked && legacy) { return (errSecInteractionNotAllowed, nil) }
            return (errSecSuccess, record)
        }, update: { _, attributes in
            guard record != nil else { return errSecItemNotFound }
            if denyUpdate { return errSecInteractionNotAllowed }
            record = record!.merging(attributes) { _, value in value }; updates += 1
            return errSecSuccess
        }, add: { attributes in
            record = attributes; return errSecSuccess
        }, delete: { _ in record = nil; return errSecSuccess })
        let missing = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(missing == nil)
        record = [kSecValueData as String: Data(fixturePassword.utf8),
                  kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        locked = true
        do {
            _ = try WiFiCredentials.password(for: "fixture", access: access)
            fatalError("legacy credential must be unavailable while locked")
        } catch {
            precondition((error as NSError).code == Int(errSecInteractionNotAllowed))
            let text = WiFiCredentials.readFailureDescription(error)
            precondition(text.contains("OSStatus=") && !text.contains(fixturePassword))
        }
        precondition(updates == 0 && record != nil)
        locked = false
        let migrated = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(migrated == fixturePassword && updates == 1)
        precondition(record?[kSecAttrAccessible as String] as? String == kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        locked = true
        let background = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(background == fixturePassword && updates == 1)
        firstUnlock = false
        do {
            _ = try WiFiCredentials.password(for: "fixture", access: access)
            fatalError("credential must remain unavailable before first unlock after restart")
        } catch { precondition((error as NSError).code == Int(errSecInteractionNotAllowed)) }
        firstUnlock = true
        try WiFiCredentials.save("", for: "fixture", access: access)
        let openNetwork = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(openNetwork == "")
        try WiFiCredentials.forget("fixture", access: access)
        try WiFiCredentials.save(fixturePassword, for: "fixture", access: access)
        let newlySaved = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(newlySaved == fixturePassword)
        record?[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        locked = false; denyUpdate = true
        do {
            _ = try WiFiCredentials.password(for: "fixture", access: access)
            fatalError("failed migration must not be reported as migrated")
        } catch { precondition(record != nil) }
        denyUpdate = false
        let retried = try WiFiCredentials.password(for: "fixture", access: access)
        precondition(retried == fixturePassword)
        let suite = "DashCast.ResetSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("test-network", forKey: "wifiSSID")
        defaults.set("1024x600", forKey: "lastConnectedInstrumentResolution")
        defaults.set(true, forKey: "autoConnectInstrument")
        var services: [String] = []
        let resetAccess = WiFiCredentials.Access(read: { _ in fatalError("Reset must not read secrets") },
            update: { _, _ in fatalError("Unexpected update") }, add: { _ in fatalError("Unexpected add") },
            delete: { query in
                precondition(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
                precondition(query[kSecAttrAccount as String] == nil, "Reset must clear all SSIDs within the service")
                services.append(query[kSecAttrService as String] as! String)
                return errSecItemNotFound
            })
        try AppPreferencesReset.perform(defaults: defaults, bundleIdentifier: suite, access: resetAccess)
        precondition(defaults.persistentDomain(forName: suite)?.isEmpty != false)
        precondition(services == ["local.tds.carkit.wifi", "local.tds.carkit.controllers", "local.tds.carkit.airplay"])
        defaults.set("retained", forKey: "wifiSSID")
        let rejectedReset = WiFiCredentials.Access(read: resetAccess.read, update: resetAccess.update, add: resetAccess.add,
            delete: { _ in errSecInteractionNotAllowed })
        do {
            try AppPreferencesReset.perform(defaults: defaults, bundleIdentifier: suite, access: rejectedReset)
            fatalError("Keychain failure must not be reported as a completed reset")
        } catch { precondition(defaults.string(forKey: "wifiSSID") == "retained") }
        print("PASS: App reset scopes three generic-password services, clears preference history, and preserves preferences on Keychain failure without file operations")
        print("PASS: Wi-Fi keychain locked legacy failure, unlock migration, background reread, reboot restriction, open-network credentials and migration retry without real keychain access")
    }
}
