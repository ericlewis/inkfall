import Foundation
import Security

// Serialize blocking Keychain operations away from the menu's main actor.
actor ElevenLabsKeychain {
    static let shared = ElevenLabsKeychain()

    struct Calls: Sendable {
        typealias Query = [String: Any]
        let lookup: @Sendable (Query) -> (OSStatus, Data?)
        let add: @Sendable (Query) -> OSStatus
        let update: @Sendable (Query, Query) -> OSStatus
        let remove: @Sendable (Query) -> OSStatus

        static let system = Calls(
            lookup: { query in
                var result: CFTypeRef?
                let status = SecItemCopyMatching(query as CFDictionary, &result)
                return (status, result as? Data)
            },
            add: { SecItemAdd($0 as CFDictionary, nil) },
            update: { SecItemUpdate($0 as CFDictionary, $1 as CFDictionary) },
            remove: { SecItemDelete($0 as CFDictionary) }
        )
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    // The default macOS keychain is local. Omit synchronization and access groups.
    private let item: Calls.Query = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.ericlewis.inkfall.elevenlabs",
        kSecAttrAccount as String: "api-key",
    ]
    private let calls: Calls

    init(calls: Calls = .system) { self.calls = calls }

    func contains() throws -> Bool {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        switch calls.lookup(query).0 {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw Failure("Couldn’t check Keychain for a saved ElevenLabs API key.")
        }
    }

    private func valid(_ data: Data) -> Bool {
        !data.isEmpty && data.count <= 4096 && data.allSatisfy { (33...126).contains($0) }
    }

    func load() throws -> String {
        var query = item
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        let (status, data) = calls.lookup(query)
        if status == errSecItemNotFound { throw Failure("No ElevenLabs API key is saved in Keychain.") }
        guard status == errSecSuccess, let data, valid(data) else {
            throw Failure("Couldn’t read the saved ElevenLabs API key. Enter it again or allow Keychain access.")
        }
        return String(decoding: data, as: UTF8.self)
    }

    // Before the first connection the restored voice has no in-memory key.
    // Re-entering the same credential must not invalidate that selection.
    @discardableResult
    func save(_ key: String, compareSaved: Bool = false) throws -> Bool {
        let data = Data(key.utf8)
        guard valid(data) else { throw Failure("Enter a valid ElevenLabs API key.") }
        if compareSaved, (try? load()) == key { return false }
        var entry = item
        entry[kSecValueData as String] = data
        entry[kSecAttrLabel as String] = "Inkfall ElevenLabs API key"
        var status = calls.add(entry)
        if status == errSecDuplicateItem {
            status = calls.update(item, [kSecValueData as String: data])
        }
        guard status == errSecSuccess else {
            throw Failure("Couldn’t save the ElevenLabs API key. Allow Keychain access and try again.")
        }
        return true
    }

    func remove() throws {
        let status = calls.remove(item)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Failure("Couldn’t remove the ElevenLabs API key. Allow Keychain access and try again.")
        }
    }
}
