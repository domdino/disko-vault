import Foundation
import Security
import CommonCrypto

enum SecretError: LocalizedError {
    case keychain(OSStatus)
    var errorDescription: String? {
        guard case .keychain(let status) = self else { return nil }
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return "The password couldn't be saved in your Keychain, so nothing was locked. \(reason)"
    }
}

/// Keychain-backed secrets.
///
/// - App-lock passwords are kept as a salted PBKDF2-HMAC-SHA256 hash.
/// - A vault's password is kept only when the user asks for Touch ID unlock.
///   It sits in the login Keychain, readable by this app while the Mac is
///   unlocked: Touch ID is a check this app makes, not a lock on the item.
enum SecretStore {
    private static let appLockService = "media.disko.vault.applock"
    private static let vaultPwService = "media.disko.vault.vaultpw"
    /// OWASP's figure for PBKDF2-HMAC-SHA256. Older records carry their own.
    private static let rounds = 600_000

    private struct AppHash: Codable {
        var salt: Data
        var hash: Data
        var rounds: Int
    }

    // MARK: App-lock passwords (hashed)

    static func setAppPassword(bundleID: String, password: String) throws {
        var salt = Data(count: 16)
        let status = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        guard status == errSecSuccess else { throw SecretError.keychain(status) }
        let record = AppHash(salt: salt, hash: pbkdf2(password, salt: salt, rounds: rounds), rounds: rounds)
        try set(service: appLockService, account: bundleID, data: JSONEncoder().encode(record))
    }

    static func verifyAppPassword(bundleID: String, password: String) -> Bool {
        guard let data = get(service: appLockService, account: bundleID),
              let record = try? JSONDecoder().decode(AppHash.self, from: data) else { return false }
        let candidate = pbkdf2(password, salt: record.salt, rounds: record.rounds)
        guard candidate.count == record.hash.count,
              zip(candidate, record.hash).reduce(UInt8(0), { $0 | ($1.0 ^ $1.1) }) == 0 else { return false }
        if record.rounds < rounds { try? setAppPassword(bundleID: bundleID, password: password) }
        return true
    }

    static func removeAppPassword(bundleID: String) { delete(service: appLockService, account: bundleID) }

    // MARK: Vault passwords (only when asked)

    static func setVaultPassword(vaultID: UUID, password: String) throws {
        try set(service: vaultPwService, account: vaultID.uuidString, data: Data(password.utf8))
    }

    static func vaultPassword(vaultID: UUID) -> String? {
        get(service: vaultPwService, account: vaultID.uuidString).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func removeVaultPassword(vaultID: UUID) { delete(service: vaultPwService, account: vaultID.uuidString) }

    // MARK: - Helpers

    private static func pbkdf2(_ password: String, salt: Data, rounds: Int) -> Data {
        var derived = [UInt8](repeating: 0, count: 32)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count,
                                          [UInt8](salt), salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                          UInt32(rounds), &derived, derived.count)
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return Data(derived)
    }

    private static func query(_ service: String, _ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    private static func set(service: String, account: String, data: Data) throws {
        let base = query(service, account)
        var status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(base.merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SecretError.keychain(status) }
    }

    private static func get(service: String, account: String) -> Data? {
        var result: AnyObject?
        let wanted = query(service, account).merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 }
        return SecItemCopyMatching(wanted as CFDictionary, &result) == errSecSuccess ? result as? Data : nil
    }

    private static func delete(service: String, account: String) {
        SecItemDelete(query(service, account) as CFDictionary)
    }
}
