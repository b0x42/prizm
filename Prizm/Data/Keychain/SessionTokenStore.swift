import Foundation
import os.log

/// The refresh token of the active profile, tied to the profile it was read from so the
/// renewed tokens can never be written under another account.
nonisolated struct StoredRefreshToken: Sendable {
    let profileId: UUID
    let value: String
}

/// Gives `PrizmAPIClientImpl` access to the persisted session tokens, so it can renew an
/// expired access token without depending on `AuthRepositoryImpl`.
protocol SessionTokenStore: Sendable {
    func activeRefreshToken() -> StoredRefreshToken?
    func save(accessToken: String, refreshToken: String?, for profileId: UUID)
}

/// Keychain-backed `SessionTokenStore`.
///
/// - Security goal: tokens stay in the Keychain under the per-profile namespace written by
///   `AuthRepositoryImpl`; token values are never logged.
/// - Not done here: no vault key material is read. Renewing a session does not unlock a vault.
final class SessionTokenStoreImpl: SessionTokenStore {

    private let keychain: any KeychainService
    private let logger = Logger(subsystem: "com.prizm", category: "SessionTokenStore")

    init(keychain: any KeychainService) {
        self.keychain = keychain
    }

    func activeRefreshToken() -> StoredRefreshToken? {
        do {
            let rawId = String(decoding: try keychain.read(key: KeychainKey.activeProfileId), as: UTF8.self)
            guard let profileId = UUID(uuidString: rawId) else {
                logger.error("Active profile identifier is malformed")
                return nil
            }
            let token = try keychain.read(key: KeychainKey.profile(profileId, "refreshToken"))
            return StoredRefreshToken(profileId: profileId, value: String(decoding: token, as: UTF8.self))
        } catch {
            logger.error("Refresh token unavailable: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    func save(accessToken: String, refreshToken: String?, for profileId: UUID) {
        let refreshKey = KeychainKey.profile(profileId, "refreshToken")
        do {
            // The profile may have been removed while the renewal was in flight. Its secrets
            // were deleted then and must not be recreated.
            _ = try keychain.read(key: refreshKey)
            // Refresh token first: with rotation, losing it would sign the user out, whereas a
            // stale access token is simply renewed again.
            if let refreshToken {
                try keychain.write(data: Data(refreshToken.utf8), key: refreshKey)
            }
            try keychain.write(
                data: Data(accessToken.utf8),
                key: KeychainKey.profile(profileId, "accessToken")
            )
        } catch {
            // Non-fatal: the API client already holds the new access token in memory.
            logger.error("Failed to persist renewed tokens: \(error.localizedDescription, privacy: .public)")
        }
    }
}
