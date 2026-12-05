import ClaudeMeterCore
import Foundation

/// Exchanges a refresh token for fresh tokens at Anthropic's OAuth token endpoint, using
/// the public client id (`AuthEndpoints`) so the grant matches the stored credential.
struct TokenRefresher {
    var session: URLSession = .shared

    /// The refreshed tokens; the refresh token carries over when the response omits it.
    func refresh(refreshToken: String, now: Date = Date()) async throws -> AuthTokens {
        var request = URLRequest(url: AuthEndpoints.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AuthEndpoints.betaHeader, forHTTPHeaderField: "anthropic-beta")

        let body: [String: Any] = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": AuthEndpoints.clientID,
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UsageError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else { throw UsageError.refreshFailed }
        guard (200 ..< 300).contains(http.statusCode) else {
            // 400/401/403 mean the grant itself was rejected (revoked / expired refresh token) —
            // that never recovers without a new sign-in. Anything else (5xx, odd shapes) is
            // treated as transient so a flaky token endpoint doesn't sign the user out.
            if [400, 401, 403].contains(http.statusCode) { throw UsageError.sessionExpired }
            throw UsageError.refreshFailed
        }
        guard let tokens = ClaudeTokenResponseDecoder.tokens(
            from: data, previousRefreshToken: refreshToken, now: now,
        ) else {
            throw UsageError.refreshFailed
        }
        return tokens
    }
}
