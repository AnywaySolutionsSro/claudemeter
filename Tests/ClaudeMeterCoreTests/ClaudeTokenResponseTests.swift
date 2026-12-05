@testable import ClaudeMeterCore
import Foundation
import Testing

/// One parser for Anthropic's token endpoint, shared by the login exchange and the refresh.
struct ClaudeTokenResponseTests {
    private let now = Date(timeIntervalSince1970: 1_796_000_000)

    private func body(_ json: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
    }

    @Test func aFullResponseBuildsTokens() {
        let data = body(["access_token": "at", "refresh_token": "rt", "expires_in": 28800, "scope": "user:profile"])
        #expect(ClaudeTokenResponseDecoder.tokens(from: data, previousRefreshToken: nil, now: now) == AuthTokens(
            accessToken: "at", refreshToken: "rt", expiresAt: now.addingTimeInterval(28800),
        ))
    }

    @Test func aRefreshWithoutANewRefreshTokenKeepsThePreviousOne() {
        let data = body(["access_token": "at2", "expires_in": 3600])
        let tokens = ClaudeTokenResponseDecoder.tokens(from: data, previousRefreshToken: "rt1", now: now)
        #expect(tokens?.refreshToken == "rt1")
        #expect(tokens?.accessToken == "at2")
    }

    @Test func expiryIsOptionalAndMayBeAString() {
        let none = ClaudeTokenResponseDecoder.tokens(
            from: body(["access_token": "at"]), previousRefreshToken: nil, now: now,
        )
        #expect(none == AuthTokens(accessToken: "at", refreshToken: nil, expiresAt: nil))
        let string = ClaudeTokenResponseDecoder.tokens(
            from: body(["access_token": "at", "expires_in": "60"]), previousRefreshToken: nil, now: now,
        )
        #expect(string?.expiresAt == now.addingTimeInterval(60))
    }

    @Test func noAccessTokenOrNoJSONIsNoTokens() {
        #expect(ClaudeTokenResponseDecoder.tokens(from: body(["refresh_token": "rt"]), previousRefreshToken: nil,
                                                  now: now) == nil)
        #expect(ClaudeTokenResponseDecoder.tokens(from: body(["access_token": ""]), previousRefreshToken: nil,
                                                  now: now) == nil)
        #expect(ClaudeTokenResponseDecoder.tokens(from: body(["access_token": 42]), previousRefreshToken: nil,
                                                  now: now) == nil)
        #expect(ClaudeTokenResponseDecoder.tokens(from: Data("nope".utf8), previousRefreshToken: nil, now: now) == nil)
    }
}
