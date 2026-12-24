import Foundation
import HelioBLE
import HelioProtocol
import Security

/// What `StrapService` needs from `KeychainKeyStore`, so that tests can make it fail.
protocol KeyStoring: Sendable {
    func load() throws -> AuthKey?
    /// Replaces the stored key. When it throws, the old one is still there.
    func save(_ key: AuthKey) throws
    func delete() throws
}

/// The strap's auth key in the Keychain. The only place on the phone where it is kept.
struct KeychainKeyStore: KeyStoring {
    struct Failure: Error, Equatable {
        let status: OSStatus
    }

    var service = AppIdentifiers.current.authKeyService

    /// Readable while the phone is locked, because the background sync needs it, but not before the first unlock
    /// after a restart. Not in backups and not in iCloud Keychain.
    static var accessibility: CFString { kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }

    private var query: [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "strap",
            kSecAttrSynchronizable: false,
        ]
    }

    /// Nil when there is no key. Throws when it cannot be read now, for example before the first unlock.
    func load() throws -> AuthKey? {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(
            query.merging([kSecReturnData: true]) { $1 } as CFDictionary, &result)
        switch status {
        case errSecSuccess: return (result as? Data).flatMap { try? AuthKey(bytes: [UInt8]($0)) }
        case errSecItemNotFound: return nil
        default: throw Failure(status: status)
        }
    }

    func save(_ key: AuthKey) throws {
        let values: [CFString: Any] = [kSecValueData: Data(key.bytes), kSecAttrAccessible: Self.accessibility]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
