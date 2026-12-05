import ClaudeMeterCore
import Foundation

/// Everything that can go wrong between "check GitHub" and "relaunch the new build".
/// Messages are user-facing (shown in the dropdown and in the failure notification).
enum UpdateError: LocalizedError, Equatable {
    case network(String)
    case httpStatus(Int)
    case checksumMalformed
    case checksumMismatch
    /// The body was larger than any ClaudeMeter release could be, or than the release said.
    case archiveTooLarge
    /// The connection ended before the announced size arrived.
    case downloadTruncated
    case unpackFailed(String)
    case bundleMissing
    case signatureInvalid(String)
    /// The revocation round-trip to Apple didn't complete (offline, responder down).
    /// Nothing is known to be wrong with the bundle; the stage is kept.
    case revocationUnreachable(String)
    case versionMismatch(expected: String, found: String)
    case installFailed(String)

    var errorDescription: String? {
        switch self {
        case let .network(detail): "Couldn't reach GitHub: \(detail)"
        case let .httpStatus(code): "GitHub answered HTTP \(code)."
        case .checksumMalformed: "The release's checksum file is unreadable."
        case .checksumMismatch: "The download's checksum doesn't match the release — not installed."
        case .archiveTooLarge: "The download is larger than a ClaudeMeter release can be — not installed."
        case .downloadTruncated: "The download ended early. Check the connection and try again."
        case let .unpackFailed(detail): "Couldn't unpack the download: \(detail)"
        case .bundleMissing: "The download didn't contain ClaudeMeter.app."
        case let .signatureInvalid(detail): "The download isn't signed by ClaudeMeter's developer — not installed. (\(detail))"
        case .revocationUnreachable:
            "Couldn't reach Apple to confirm the update's signature. Check the connection and try again."
        case let .versionMismatch(expected, found):
            "The downloaded app reports version \(found), expected \(expected) — not installed."
        case let .installFailed(detail): "Couldn't replace the installed app: \(detail)"
        }
    }

    /// What a failed install says about the stage (`InstallFailure.keepsStage`).
    var installFailure: InstallFailure {
        switch self {
        case .revocationUnreachable: .revocationUnreachable
        case .installFailed: .swapFailed
        default: .untrusted
        }
    }
}
