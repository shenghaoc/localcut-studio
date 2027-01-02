import Foundation
import Security

/// Saves a stream key for each service in the login keychain. A test passes its
/// own functions.
///
/// The app is signed ad hoc, so the data protection keychain refuses it. In the
/// login keychain an item belongs to the build that saved it: macOS asks the
/// user before another build can read it. A call can wait for that answer, so
/// `PublishSettings` makes them on a queue of its own.
nonisolated struct StreamKeyStore: Sendable {
    var load: @Sendable (PublishEndpointType) throws -> String?
    var save: @Sendable (String, PublishEndpointType) throws -> Void
    var remove: @Sendable (PublishEndpointType) throws -> Void

    struct Failure: LocalizedError, Equatable {
        let status: OSStatus
        var errorDescription: String? {
            SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)."
        }
    }

    static let keychain = keychain(service: "com.localcut.studio.publish")

    static func keychain(service: String) -> StreamKeyStore {
        @Sendable func item(_ type: PublishEndpointType, _ more: [CFString: Any] = [:]) -> CFDictionary {
            let base: [CFString: Any] = [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: type.rawValue,
            ]
            return base.merging(more) { $1 } as CFDictionary
        }
        @Sendable func check(_ status: OSStatus) throws {
            guard status == errSecSuccess else { throw Failure(status: status) }
        }
        @Sendable func remove(_ type: PublishEndpointType) throws {
            let status = SecItemDelete(item(type))
            if status != errSecItemNotFound { try check(status) }
        }
        return StreamKeyStore(
            load: { type in
                var result: CFTypeRef?
                let status = SecItemCopyMatching(item(type, [kSecReturnData: true]), &result)
                if status == errSecItemNotFound { return nil }
                try check(status)
                return (result as? Data).map { String(decoding: $0, as: UTF8.self) }
            },
            save: { key, type in
                // A new item, not an update: an updated one still belongs to the
                // build that made it, and this build could not read it.
                try remove(type)
                try check(SecItemAdd(item(type, [
                    kSecValueData: Data(key.utf8),
                    kSecAttrLabel: "LocalCut Studio – \(type.displayName) stream key",
                ]), nil))
            },
            remove: remove)
    }
}
