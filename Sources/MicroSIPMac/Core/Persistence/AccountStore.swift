import Foundation

public actor AccountStore {
    private let directoryURL: URL
    private let fileURL: URL
    private let keychain: any KeychainProtocol

    public init(directoryURL: URL, keychain: any KeychainProtocol) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appendingPathComponent("accounts.json", isDirectory: false)
        self.keychain = keychain
    }

    public func loadAccounts() throws -> [SipAccount] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([SipAccount].self, from: data)
    }

    public func saveAccount(
        _ account: SipAccount,
        password: String?,
        tlsKeyPassword: String?
    ) throws {
        var accounts = try loadAccounts()
        if let index = accounts.firstIndex(where: { $0.id == account.id }) {
            accounts[index] = account
        } else {
            accounts.append(account)
        }
        try writeAccounts(accounts)

        if let password {
            let key = passwordKey(for: account.id)
            if password.isEmpty {
                try keychain.deleteSecret(accountKey: key)
            } else {
                try keychain.saveSecret(password, accountKey: key)
            }
        }

        if let tlsKeyPassword {
            let key = tlsKeyPasswordKey(for: account.id)
            if tlsKeyPassword.isEmpty {
                try keychain.deleteSecret(accountKey: key)
            } else {
                try keychain.saveSecret(tlsKeyPassword, accountKey: key)
            }
        }
    }

    public func deleteAccount(id: UUID) throws {
        var accounts = try loadAccounts()
        accounts.removeAll { $0.id == id }
        try writeAccounts(accounts)

        try keychain.deleteSecret(accountKey: passwordKey(for: id))
        try keychain.deleteSecret(accountKey: tlsKeyPasswordKey(for: id))
    }

    public func password(for id: UUID) -> String {
        (try? keychain.loadSecret(accountKey: passwordKey(for: id))) ?? ""
    }

    public func tlsKeyPassword(for id: UUID) -> String {
        (try? keychain.loadSecret(accountKey: tlsKeyPasswordKey(for: id))) ?? ""
    }

    private func writeAccounts(_ accounts: [SipAccount]) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(accounts)
        try data.write(to: fileURL, options: [.atomic])
    }

    private func passwordKey(for id: UUID) -> String {
        "\(id.uuidString).password"
    }

    private func tlsKeyPasswordKey(for id: UUID) -> String {
        "\(id.uuidString).tlsKeyPassword"
    }
}
