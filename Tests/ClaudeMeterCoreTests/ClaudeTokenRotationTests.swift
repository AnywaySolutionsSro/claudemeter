@testable import ClaudeMeterCore
import Foundation
import Testing

/// What to do with freshly refreshed Claude tokens, given what the Keychain item holds
/// now. The refresh token rotates, so losing the fresh tokens to a transient Keychain
/// error would leave only a spent refresh token behind — a sign-out in disguise.
struct ClaudeTokenRotationTests {
    private let fresh = AuthTokens(accessToken: "a2", refreshToken: "r2", expiresAt: nil)

    private func stored(_ refresh: String?) -> AuthTokens {
        AuthTokens(accessToken: "stored", refreshToken: refresh, expiresAt: nil)
    }

    @Test func theItemStillHoldingTheGrantWeRenewedIsOverwritten() {
        #expect(ClaudeTokenRotation.decide(item: .found(stored("r1")), renewed: "r1") == .save)
    }

    @Test func aMissingItemMeansSignedOutElsewhere() {
        // Writing now would resurrect an account the user just removed.
        #expect(ClaudeTokenRotation.decide(item: .missing, renewed: "r1") == .signedOut)
    }

    @Test func aDifferentGrantInTheItemWinsAndIsNeverOverwritten() {
        // Someone else refreshed, or the user signed in again meanwhile.
        let newer = stored("r9")
        #expect(ClaudeTokenRotation.decide(item: .found(newer), renewed: "r1") == .adopt(newer))
        let noRefresh = stored(nil)
        #expect(ClaudeTokenRotation.decide(item: .found(noRefresh), renewed: "r1") == .adopt(noRefresh))
    }

    @Test func anUnreadableItemKeepsTheFreshTokensInMemory() {
        #expect(ClaudeTokenRotation.decide(item: .unreadable, renewed: "r1") == .keepInMemory)
    }
}
