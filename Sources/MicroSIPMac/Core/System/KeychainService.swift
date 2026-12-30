import Foundation
import Security

public enum KeychainError: Error, LocalizedError, Equatable, Sendable {
    case unhandledError(status: OSStatus)
    case invalidSecretData

    public var errorDescription: String? {
        switch self {
        case .unhandledError(let status):
            if let message = SecCopyErrorMessageString(status, nil) as String? {
                return "Keychain error (\(status)): \(message)"
            }
            return "Keychain error (\(status))."
        case .invalidSecretData:
            return "Keychain returned invalid UTF-8 secret data."
        }
    }
}

public protocol KeychainProtocol: Sendable {
    func saveSecret(_ value: String, accountKey: String) throws
    func loadSecret(accountKey: String) throws -> String?
    func deleteSecret(accountKey: String) throws
}

/// Standard macOS Login Keychain storage using `kSecClassGenericPassword`.
/// Does NOT use `kSecUseDataProtectionKeychain`, ensuring compatibility with ad-hoc signing.
public final class KeychainService: KeychainProtocol {
    public let service: String

    public init(service: String = "com.microsipmac.sip-account") {
        self.service = service
    }

    public func saveSecret(_ value: String, accountKey: String) throws {
        let data = Data(value.utf8)

        let addQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
            kSecValueData as String: data
        ]

        let status = SecItemAdd(addQuery as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let matchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: accountKey
            ]
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: data
            ]
            let updateStatus = SecItemUpdate(matchQuery as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainError.unhandledError(status: updateStatus)
            }
            return
        }

        guard status == errSecSuccess else {
            throw KeychainError.unhandledError(status: status)
        }
    }

    public func loadSecret(accountKey: String) throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.unhandledError(status: status)
        }
        guard let data = item as? Data,
              let secret = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidSecretData
        }
        return secret
    }

    public func deleteSecret(accountKey: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountKey
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.unhandledError(status: status)
        }
    }
}
