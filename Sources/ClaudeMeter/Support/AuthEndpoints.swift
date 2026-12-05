import Foundation

/// OAuth endpoints and parameters for Anthropic's Claude (subscription) accounts, recovered
/// from the Claude Code CLI. The client id and beta header are public values, not secrets.
/// The single source for the login, the token refresh and the usage request.
enum AuthEndpoints {
    static let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    /// Least privilege: the app only ever calls `GET /api/oauth/usage`, so it asks for
    /// the profile scope alone — not Claude Code's `org:create_api_key user:inference`.
    /// If the usage endpoint ever refuses a profile-only token (a 401/403 right after a
    /// fresh sign-in), add back `user:inference` — only that one. A refresh keeps the
    /// scopes of the original grant, so existing logins change only when signing in again.
    static let scope = "user:profile"
    static let redirectURI = "https://platform.claude.com/oauth/code/callback"
    static let authorizeURL = "https://claude.ai/oauth/authorize"
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let betaHeader = "oauth-2025-04-20"
}

enum AuthError: Error, LocalizedError, Equatable {
    case invalidResponse
    case exchangeFailed(Int)
    case notAuthenticated
    /// The browser never came back within the loopback server's timeout.
    case timedOut

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            "Sign-in failed: unexpected response. Please try again."
        case let .exchangeFailed(code):
            "Sign-in failed (HTTP \(code)). Check the code and try again."
        case .notAuthenticated:
            "Not connected. Click Connect to sign in."
        case .timedOut:
            "Sign-in timed out waiting for the browser. Please try again."
        }
    }
}
