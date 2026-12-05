import ClaudeMeterCore
import Foundation
import OSLog

/// Supplies a valid access token to the usage client.
protocol AccessTokenProvider {
    func validAccessToken(now: Date) async throws -> String
    func forceRefresh(now: Date) async throws -> String
}

/// Owns ClaudeMeter's OAuth tokens in its **own** Keychain item (`com.jakubzak.claudemeter.oauth`).
/// Because the app created the item, it reads it back without prompting; refreshes are written
/// straight back to it. No interaction with Claude Code's credential.
///
/// The refresh token rotates, so after a successful refresh the fresh tokens are the only
/// live grant. Where they go is `ClaudeTokenRotation.decide`: a write that fails, or an
/// item that can't be read back, keeps them in memory (`pending`) and retries the write
/// on the next use — never drops them.
final class AccountStore: AccessTokenProvider, @unchecked Sendable {
    static let service = "com.jakubzak.claudemeter.oauth"
    static let account = "default"
    private static let log = Logger(subsystem: "com.jakubzak.claudemeter", category: "auth")

    private let keychain = Keychain(service: service)
    private let refresher = TokenRefresher()

    /// Tokens to use, and the refresh token the Keychain item holds for them — which
    /// differs from theirs while a write is pending.
    private struct Lineage {
        let tokens: AuthTokens
        let itemHolds: String?
    }

    private let lock = NSLock()
    /// Fresh tokens whose write hasn't landed yet. Guarded by `lock`.
    private var pending: Lineage?

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }()

    var isAuthenticated: Bool { (try? load()) != nil }

    /// The stored tokens; `AuthError.notAuthenticated` when there is no item (never
    /// signed in, or the item was removed outside the app), so callers land on the
    /// signed-out path instead of a generic error.
    func load() throws -> AuthTokens {
        let data: Data
        do {
            data = try keychain.read()
        } catch KeychainError.notFound {
            throw AuthError.notAuthenticated
        }
        return try decoder.decode(AuthTokens.self, from: data)
    }

    /// A new sign-in: it supersedes anything still pending.
    func save(_ tokens: AuthTokens) throws {
        setPending(nil)
        try write(tokens)
    }

    func clear() {
        setPending(nil)
        try? keychain.delete(account: Self.account)
    }

    func validAccessToken(now: Date = Date()) async throws -> String {
        let lineage = try current()
        if !lineage.tokens.isExpired(now: now) { return lineage.tokens.accessToken }
        return try await refreshAndSave(lineage, now: now)
    }

    func forceRefresh(now: Date = Date()) async throws -> String {
        try await refreshAndSave(current(), now: now)
    }

    /// The stored tokens — or pending fresh ones, after another attempt to write them.
    private func current() throws -> Lineage {
        guard let pending = takePending(), let itemHolds = pending.itemHolds else {
            let stored = try load()
            return Lineage(tokens: stored, itemHolds: stored.refreshToken)
        }
        return try settle(pending.tokens, itemHolds: itemHolds)
    }

    private func refreshAndSave(_ lineage: Lineage, now: Date) async throws -> String {
        guard let refreshToken = lineage.tokens.refreshToken else { throw AuthError.notAuthenticated }
        let refreshed = try await refresher.refresh(refreshToken: refreshToken, now: now)
        return try settle(refreshed, itemHolds: lineage.itemHolds ?? refreshToken).tokens.accessToken
    }

    /// Write `fresh` over the item if it still holds `itemHolds`. The user may have signed
    /// out (item missing) or in again / another refresh landed (another grant) while the
    /// request was in flight — writing then would resurrect or clobber an account.
    private func settle(_ fresh: AuthTokens, itemHolds: String) throws -> Lineage {
        switch ClaudeTokenRotation.decide(item: readItem(), renewed: itemHolds) {
        case .save:
            do {
                try write(fresh)
                return Lineage(tokens: fresh, itemHolds: fresh.refreshToken)
            } catch {
                Self.log
                    .notice(
                        "token write failed, keeping the refreshed login in memory: \(String(describing: error), privacy: .public)",
                    )
                return keep(fresh, itemHolds: itemHolds)
            }
        case .keepInMemory:
            Self.log.notice("login item unreadable after a refresh, keeping the refreshed login in memory")
            return keep(fresh, itemHolds: itemHolds)
        case .signedOut:
            throw AuthError.notAuthenticated
        case let .adopt(stored):
            return Lineage(tokens: stored, itemHolds: stored.refreshToken)
        }
    }

    private func keep(_ fresh: AuthTokens, itemHolds: String) -> Lineage {
        let lineage = Lineage(tokens: fresh, itemHolds: itemHolds)
        setPending(lineage)
        return lineage
    }

    private func readItem() -> ClaudeTokenRotation.Item {
        do {
            return try .found(load())
        } catch AuthError.notAuthenticated {
            return .missing
        } catch {
            return .unreadable
        }
    }

    private func write(_ tokens: AuthTokens) throws {
        try keychain.write(encoder.encode(tokens), account: Self.account)
    }

    private func takePending() -> Lineage? {
        lock.lock()
        defer { lock.unlock() }
        let taken = pending
        pending = nil
        return taken
    }

    private func setPending(_ lineage: Lineage?) {
        lock.lock()
        defer { lock.unlock() }
        pending = lineage
    }
}
