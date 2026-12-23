import Foundation
import Security
import Synchronization

/// The secret for one connection: a password, an S3 secret key, or an SSH private key.
public struct ConnectionSecret: Codable, Hashable, Sendable {
    /// Password (SFTP, WebDAV) or secret access key (S3).
    public var password: String?
    /// OpenSSH private key text (SFTP key sign-in).
    public var privateKey: String?
    public var privateKeyPassphrase: String?

    public init(password: String? = nil, privateKey: String? = nil, privateKeyPassphrase: String? = nil) {
        self.password = password
        self.privateKey = privateKey
        self.privateKeyPassphrase = privateKeyPassphrase
    }

    public var isEmpty: Bool {
        (password ?? "").isEmpty && (privateKey ?? "").isEmpty
    }
}

public enum SecretStoreError: Error, Equatable, Sendable {
    case keychain(OSStatus)
}

public protocol SecretStore: Sendable {
    func secret(for id: UUID) throws -> ConnectionSecret?
    func setSecret(_ secret: ConnectionSecret, for id: UUID) throws
    func removeSecret(for id: UUID) throws
}

/// Secrets in the data protection Keychain, in an access group the app and the extension share.
public struct KeychainSecretStore: SecretStore {
    public let accessGroup: String?
    public let service: String

    public init(accessGroup: String? = MountwellIdentity.keychainGroup, service: String = MountwellIdentity.keychainService) {
        self.accessGroup = accessGroup
        self.service = service
    }

    private func query(_ id: UUID) -> [String: Any] {
        var q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString,
            kSecUseDataProtectionKeychain as String: true,
        ]
        if let accessGroup { q[kSecAttrAccessGroup as String] = accessGroup }
        return q
    }

    public func secret(for id: UUID) throws -> ConnectionSecret? {
        var q = query(id)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw SecretStoreError.keychain(status) }
        return try JSONDecoder().decode(ConnectionSecret.self, from: data)
    }

    public func setSecret(_ secret: ConnectionSecret, for id: UUID) throws {
        let data = try JSONEncoder().encode(secret)
        let status = SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query(id)
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            add[kSecAttrLabel as String] = "Mountwell connection"
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw SecretStoreError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw SecretStoreError.keychain(status)
        }
    }

    public func removeSecret(for id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SecretStoreError.keychain(status) }
    }
}

/// For tests and fixture mode.
public final class InMemorySecretStore: SecretStore {
    private let storage = Mutex<[UUID: ConnectionSecret]>([:])
    public init() {}
    public func secret(for id: UUID) throws -> ConnectionSecret? { storage.withLock { $0[id] } }
    public func setSecret(_ secret: ConnectionSecret, for id: UUID) throws { storage.withLock { $0[id] = secret } }
    public func removeSecret(for id: UUID) throws { _ = storage.withLock { $0.removeValue(forKey: id) } }
}
