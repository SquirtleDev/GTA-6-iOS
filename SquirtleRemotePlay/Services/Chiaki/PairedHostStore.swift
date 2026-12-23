import Foundation
import Security

/// Pairing keys for one console. Keychain only — never UserDefaults,
/// never logs. registKeyHex is kept alongside the padded key bytes
/// because the wake credential is the hex string parsed as an integer
/// (see srp_credential_from_hex / PsWake in Squirtle Dashboard).
struct PairedHost: Codable, Equatable {
    var consoleID: String
    var name: String
    var host: String
    var isPS5: Bool
    var registKey: Data       // 16 bytes, zero-padded parsed key
    var registKeyHex: String  // console hex form, for wake credential
    var morning: Data         // exactly 16 bytes (rp_key)
}

enum PairedHostStore {
    private static let service = "com.squirtle.remoteplay.paired-host"

    static func save(_ paired: PairedHost) {
        guard let data = try? JSONEncoder().encode(paired) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: paired.consoleID,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(consoleID: String) -> PairedHost? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: consoleID,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(PairedHost.self, from: data)
    }

    // PSN account ID (8 bytes little-endian, PS5 registration) — Keychain only.
    // v1 stored OAuth IDs big-endian (pairing rejected); those live under
    // "psn-account-id" and are byte-reversed once on load, then re-saved
    // under the -le account so no re-login is needed.
    static func savePSNAccountID(_ id: Data) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "psn-account-id-le",
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = id
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
    private static func loadRawPSNAccountID(account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, data.count == 8 else { return nil }
        return data
    }
    static func loadPSNAccountID() -> Data? {
        if let le = loadRawPSNAccountID(account: "psn-account-id-le") { return le }
        if let oldBE = loadRawPSNAccountID(account: "psn-account-id") {
            let fixed = Data(oldBE.reversed())
            savePSNAccountID(fixed)
            return fixed
        }
        return nil
    }

    /// Any saved paired console (for Connect after relaunch).
    static func loadAny() -> PairedHost? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let datas = items as? [Data] else { return nil }
        for d in datas {
            if let h = try? JSONDecoder().decode(PairedHost.self, from: d) { return h }
        }
        return nil
    }

    static func delete(consoleID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: consoleID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
