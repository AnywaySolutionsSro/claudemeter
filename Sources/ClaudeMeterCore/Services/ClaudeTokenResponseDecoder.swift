import Foundation

/// Lenient decoding of Anthropic's OAuth token endpoint responses — the login's code
/// exchange and the refresh share it.
public enum ClaudeTokenResponseDecoder {
    /// The tokens a response grants; `nil` without an access token. A refresh may omit
    /// the refresh token, which then carries over from `previousRefreshToken`.
    public static func tokens(from data: Data, previousRefreshToken: String?, now: Date) -> AuthTokens? {
        guard let json = LenientJSON.object(data), let access = LenientJSON.string(json["access_token"]) else {
            return nil
        }
        return AuthTokens(
            accessToken: access,
            refreshToken: LenientJSON.string(json["refresh_token"]) ?? previousRefreshToken,
            expiresAt: LenientJSON.double(json["expires_in"]).map { now.addingTimeInterval($0) },
        )
    }
}
