import Foundation

/// Where freshly refreshed Claude tokens go. A much lighter cousin of `ChatGPTRotation`:
/// the refresh token rotates, so the fresh tokens are the only valid grant once the
/// refresh succeeded — they are never dropped because of a transient Keychain error.
public enum ClaudeTokenRotation {
    /// The Keychain item as read right after the refresh.
    public enum Item: Equatable, Sendable {
        case missing
        case unreadable
        case found(AuthTokens)
    }

    public enum Action: Equatable, Sendable {
        /// The item still holds the grant we renewed: overwrite it with the fresh tokens.
        case save
        /// The item is gone — signed out meanwhile. Write nothing.
        case signedOut
        /// The item holds another grant (refreshed elsewhere, or a new sign-in): it wins.
        case adopt(AuthTokens)
        /// The item couldn't be read: keep the fresh tokens in memory and retry the
        /// write next time, over the same `renewed` grant.
        case keepInMemory
    }

    /// `renewed` is the refresh token the refresh spent.
    public static func decide(item: Item, renewed: String) -> Action {
        switch item {
        case .missing: .signedOut
        case .unreadable: .keepInMemory
        case let .found(stored): stored.refreshToken == renewed ? .save : .adopt(stored)
        }
    }
}
