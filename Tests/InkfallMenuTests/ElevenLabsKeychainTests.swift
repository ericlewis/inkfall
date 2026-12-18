import Foundation
import Security
import Testing

@testable import InkfallMenuKit

// Only the in-memory calls below are passed to the actor. No Keychain I/O.
private final class FakeKeychain: @unchecked Sendable {
    typealias Query = ElevenLabsKeychain.Calls.Query
    var data: Data?
    var events: [String] = []
    var failing: String?

    func record(_ operation: String, _ query: Query, extra: Int = 0) -> Bool {
        #expect(query[kSecClass as String] as? String == kSecClassGenericPassword as String)
        #expect(query[kSecAttrService as String] as? String == "com.ericlewis.inkfall.elevenlabs")
        #expect(query[kSecAttrAccount as String] as? String == "api-key")
        #expect(query.count == 3 + extra)
        events.append(operation)
        return operation != failing
    }

    var calls: ElevenLabsKeychain.Calls {
        .init(
            lookup: { query in
                let metadata = query[kSecReturnAttributes as String] as? Bool == true
                #expect(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
                #expect(metadata != (query[kSecReturnData as String] as? Bool == true))
                guard self.record(metadata ? "check" : "load", query, extra: 2) else { return (errSecAuthFailed, nil) }
                guard let data = self.data else { return (errSecItemNotFound, nil) }
                return (errSecSuccess, metadata ? nil : data)
            },
            add: { query in
                #expect(query[kSecAttrLabel as String] as? String == "Inkfall ElevenLabs API key")
                guard self.record("add", query, extra: 2) else { return errSecInteractionNotAllowed }
                guard self.data == nil else { return errSecDuplicateItem }
                self.data = query[kSecValueData as String] as? Data
                return errSecSuccess
            },
            update: { query, changes in
                guard self.record("update", query) else { return errSecUserCanceled }
                #expect(changes.count == 1)
                self.data = changes[kSecValueData as String] as? Data
                return errSecSuccess
            },
            remove: { query in
                guard self.record("remove", query) else { return errSecAuthFailed }
                guard self.data != nil else { return errSecItemNotFound }
                self.data = nil
                return errSecSuccess
            })
    }
}

@Suite("ElevenLabs Keychain")
struct ElevenLabsKeychainTests {
    private func rejects(_ action: () async throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) async {
        do {
            try await action()
            Issue.record("Expected Keychain error", sourceLocation: sourceLocation)
        } catch {
            let message = error.localizedDescription
            #expect(
                error is LocalizedError && message.contains("ElevenLabs") && !message.contains("mock-secret"),
                sourceLocation: sourceLocation)
        }
    }

    @Test func lifecycle() async throws {
        let fake = FakeKeychain()
        let store = ElevenLabsKeychain(calls: fake.calls)
        let missing = try await store.contains()
        #expect(!missing && fake.events == ["check"])
        await rejects { _ = try await store.load() }
        try await store.remove()

        fake.events = []
        try await store.save("mock-secret-one")
        let saved = try await store.contains()
        let first = try await store.load()
        #expect(saved && first == "mock-secret-one" && fake.events == ["add", "check", "load"])
        let unchanged = try await store.save("mock-secret-one", compareSaved: true)
        #expect(!unchanged && fake.events == ["add", "check", "load", "load"])
        let replaced = try await store.save("mock-secret-two", compareSaved: true)
        #expect(replaced)
        let changed = try await store.load()
        #expect(changed == "mock-secret-two" && Array(fake.events.suffix(3)) == ["add", "update", "load"])

        for operation in ["check", "load", "add", "update", "remove"] {
            fake.failing = operation
            await rejects {
                switch operation {
                case "check": _ = try await store.contains()
                case "load": _ = try await store.load()
                case "remove": try await store.remove()
                default: try await store.save("mock-secret-replacement")
                }
            }
            #expect(fake.events.last == operation && fake.data == Data("mock-secret-two".utf8))
        }

        fake.failing = nil
        try await store.remove()
        let remains = try await store.contains()
        #expect(!remains && fake.data == nil)
        fake.events = []
        for invalid in ["", "mock-secret\ninjected", String(repeating: "x", count: 4097)] {
            await rejects { try await store.save(invalid) }
        }
        #expect(fake.events.isEmpty)
        for invalid in [Data(), Data([0xff]), Data("mock-secret\n".utf8)] {
            fake.data = invalid
            await rejects { _ = try await store.load() }
        }
    }
}
