import Foundation
import Security

// Inkfall intentionally strips inherited credentials from third-party players.
// Use a distinct local Keychain entry for each provider. Never write credentials
// into a manifest or pass them as program arguments.
enum Credential {
    private static func item(_ provider: Provider) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.ericlewis.inkfall.cloud." + provider.rawValue,
            kSecAttrAccount as String: "api-key",
        ]
    }

    private static func valid(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 4096 && value.utf8.allSatisfy { (33...126).contains($0) }
    }

    static func read(
        _ provider: Provider, standalone: Bool,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fromKeychain: (Provider) throws -> String = load
    ) throws -> String {
        guard standalone, let value = environment[provider.variable] else {
            return try fromKeychain(provider)
        }
        // Never switch billing accounts because an explicit credential was malformed.
        guard valid(value) else {
            throw CloudError("Invalid \(provider.variable). Correct it or unset it to use Keychain.")
        }
        return value
    }

    private static func load(_ provider: Provider) throws -> String {
        var query = item(provider)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data, let key = String(data: data, encoding: .utf8), valid(key)
        else { throw CloudError("No readable \(provider.name) key. Use the installed speak --save-key command.") }
        return key
    }

    static func save(_ provider: Provider) throws {
        guard let value = ProcessInfo.processInfo.environment[provider.variable], valid(value) else {
            throw CloudError("Set \(provider.variable) before saving the key.")
        }
        let query = item(provider)
        let data = Data(value.utf8)
        var entry = query
        entry[kSecAttrLabel as String] = "Inkfall \(provider.name) speech"
        entry[kSecValueData as String] = data
        var result = SecItemAdd(entry as CFDictionary, nil)
        if result == errSecDuplicateItem {
            result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard result == errSecSuccess else { throw CloudError("Unable to save the Keychain entry.") }
    }

    static func forget(_ provider: Provider) throws {
        let result = SecItemDelete(item(provider) as CFDictionary)
        guard result == errSecSuccess || result == errSecItemNotFound else {
            throw CloudError("Unable to delete the Keychain entry.")
        }
    }
}
