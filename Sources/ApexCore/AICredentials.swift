import Foundation
import Security

/// Credentials remain in the system Keychain. Unsigned local builds use the app's classic login-Keychain ACL.
public struct KeychainCredentialStore: Sendable {
    private let service: String
    public init() { service = "com.vector.diagnostics.ai-credentials" }
    init(service: String) { self.service = service }

    public func credential(for provider: AIProvider) throws -> String? {
        let protected = try read(provider, dataProtection: true)
        switch protected {
        case .value(let value): return value
        case .missing, .unavailable:
            switch try read(provider, dataProtection: false) {
            case .value(let value): return value
            case .missing: return nil
            case .unavailable: throw AIError.keychain(errSecNotAvailable)
            }
        }
    }

    public func save(_ credential: String, for provider: AIProvider) throws {
        let value = try validatedAICredential(credential)
        let status = write(value, provider: provider, dataProtection: true)
        if status == errSecSuccess { return }
        guard unavailableDataProtection(status) else { throw AIError.keychain(status) }
        let legacy = write(value, provider: provider, dataProtection: false)
        guard legacy == errSecSuccess else { throw AIError.keychain(legacy) }
    }

    public func delete(for provider: AIProvider) throws {
        let protected = SecItemDelete(baseQuery(provider, dataProtection: true) as CFDictionary)
        guard protected == errSecSuccess || protected == errSecItemNotFound || unavailableDataProtection(protected) else { throw AIError.keychain(protected) }
        let legacy = SecItemDelete(baseQuery(provider, dataProtection: false) as CFDictionary)
        guard legacy == errSecSuccess || legacy == errSecItemNotFound else { throw AIError.keychain(legacy) }
    }

    private enum ReadResult { case value(String), missing, unavailable }

    private func read(_ provider: AIProvider, dataProtection: Bool) throws -> ReadResult {
        var query = baseQuery(provider, dataProtection: dataProtection)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return .missing }
        if dataProtection, unavailableDataProtection(status) { return .unavailable }
        guard status == errSecSuccess else { throw AIError.keychain(status) }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8) else { throw AIError.keychain(errSecDecode) }
        return .value(try validatedAICredential(value))
    }

    private func write(_ value: String, provider: AIProvider, dataProtection: Bool) -> OSStatus {
        let query = baseQuery(provider, dataProtection: dataProtection)
        var attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        if dataProtection { attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly }
        let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if update == errSecSuccess { return update }
        guard update == errSecItemNotFound else { return update }
        var item = query
        for (key, value) in attributes { item[key] = value }
        item[kSecAttrLabel as String] = "OBDVektor · \(provider.displayName) API key"
        let status = SecItemAdd(item as CFDictionary, nil)
        return status == errSecDuplicateItem ? SecItemUpdate(query as CFDictionary, attributes as CFDictionary) : status
    }

    private func unavailableDataProtection(_ status: OSStatus) -> Bool {
        status == errSecMissingEntitlement || status == errSecUnimplemented
    }

    private func baseQuery(_ provider: AIProvider, dataProtection: Bool) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: provider.rawValue,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: dataProtection]
    }
}
