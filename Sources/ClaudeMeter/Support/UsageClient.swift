import ClaudeMeterCore
import Foundation

/// Fetches live usage from `GET /api/oauth/usage`, refreshing the token once on a 401.
struct UsageClient {
    /// A decoded reading plus the body it came from — the body is what `ResponseCache`
    /// stores, and only the caller knows whether the reading is still wanted (a sign-out
    /// may have happened while it was in flight).
    struct Reading {
        let snapshot: UsageSnapshot
        let body: Data
    }

    let account: AccessTokenProvider
    var session: URLSession = .shared
    private let decoder = UsageResponseDecoder()

    init(account: AccessTokenProvider, session: URLSession = .shared) {
        self.account = account
        self.session = session
    }

    func fetch(now: Date = Date()) async throws -> Reading {
        let token = try await account.validAccessToken(now: now)
        do {
            return try await request(token: token, now: now)
        } catch UsageError.http(401) {
            // Token rejected despite passing the local expiry check — refresh once and retry.
            let fresh = try await account.forceRefresh(now: now)
            do {
                return try await request(token: fresh, now: now)
            } catch UsageError.http(401) {
                // Even a freshly refreshed token is rejected — the session is dead server-side.
                throw UsageError.sessionExpired
            }
        }
    }

    private func request(token: String, now: Date) async throws -> Reading {
        var request = URLRequest(url: AuthEndpoints.usageURL)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(AuthEndpoints.betaHeader, forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("ClaudeMeter/1.0", forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw UsageError.network(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw UsageError.network("Malformed response")
        }
        guard (200 ..< 300).contains(http.statusCode) else {
            if http.statusCode == 429 {
                let retryAfter = http.value(forHTTPHeaderField: "Retry-After")
                    .flatMap { RetryAfter.seconds($0, now: now) }
                throw UsageError.rateLimited(retryAfter: retryAfter)
            }
            throw UsageError.http(http.statusCode)
        }

        // Decoded before anything is cached: a body that doesn't decode must not
        // become the reading the next launch starts from.
        return try Reading(snapshot: decoder.decode(data, fetchedAt: now), body: data)
    }
}
