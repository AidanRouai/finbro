import Foundation
import Security

/// Balances and transactions, in a file only your macOS user can read.
public struct LedgerFile: Sendable {
    public let url: URL

    public init(directory: URL? = nil) {
        let dir = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("finbro")
        url = dir.appendingPathComponent("ledger.json")
    }

    /// An unreadable file is set aside, never overwritten.
    public func load() -> Ledger {
        guard let data = try? Data(contentsOf: url) else { return Ledger() }
        if let l = try? JSONDecoder().decode(Ledger.self, from: data) { return l }
        let aside = url.deletingLastPathComponent()
            .appendingPathComponent("ledger-unreadable-\(Int(Date().timeIntervalSince1970)).json")
        try? FileManager.default.moveItem(at: url, to: aside)
        return Ledger()
    }

    public func save(_ l: Ledger) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(l).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Plaid keys and access tokens. One Keychain entry, so macOS asks for permission once.
public struct Vault: Codable, Equatable, Sendable {
    public var credentials: Credentials?
    public var tokens: [String: String] = [:]
    public init() {}

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "local.finbro", kSecAttrAccount as String: "plaid"]
    }

    /// Throws if the entry exists but can't be read, so it's never mistaken for empty and overwritten.
    public static func load() throws -> Vault {
        var q = query
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return Vault() }
        guard status == errSecSuccess, let data = out as? Data else { throw failure(status) }
        return try JSONDecoder().decode(Vault.self, from: data)
    }

    public func save() throws {
        let data = try JSONEncoder().encode(self)
        var status = SecItemUpdate(Self.query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = Self.query
            q[kSecValueData as String] = data
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.failure(status) }
    }

    private static func failure(_ s: OSStatus) -> PlaidError {
        PlaidError(code: "KEYCHAIN", message: "Keychain access failed: "
            + ((SecCopyErrorMessageString(s, nil) as String?) ?? "error \(s)"))
    }
}
