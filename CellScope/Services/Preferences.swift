import Foundation
import Security

enum Preferences {
    private static let defaults = UserDefaults.standard

    /// The user's own carrier label, used because iOS withholds the real one.
    static let carrierLabelKey = "carrierLabel"
    static var carrierLabel: String? { defaults.string(forKey: carrierLabelKey) }

    /// The user's network, such as 311-480 for Verizon. iOS withholds this, so it is typed in.
    static let networkKey = "networkCode"
    static var network: NetworkCode? { defaults.string(forKey: networkKey).flatMap(NetworkCode.init) }

    static var recordsInBackground: Bool {
        get { defaults.bool(forKey: "recordsInBackground") }
        set { defaults.set(newValue, forKey: "recordsInBackground") }
    }

    static var policy: SamplingPolicy {
        get { defaults.data(forKey: "samplingPolicy").flatMap { try? JSONDecoder().decode(SamplingPolicy.self, from: $0) } ?? SamplingPolicy() }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "samplingPolicy") }
    }
}

/// Optional phone number typed by the user. Kept in the Keychain as "this device only", so it is not
/// synced and cannot be restored onto another device. Never exported.
enum PhoneNumberVault {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "CellScope.phoneNumber",
        kSecAttrAccount as String: "own",
    ]

    static func load() -> String? {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ number: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        let trimmed = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var q = query
        q[kSecValueData as String] = Data(trimmed.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
