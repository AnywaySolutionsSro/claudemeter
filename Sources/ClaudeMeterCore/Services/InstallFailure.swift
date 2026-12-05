/// Why installing a staged update failed — as far as deciding whether the stage is
/// still worth keeping goes. A stage was fully verified when it was staged; a failed
/// "Restart now" throws it away only when the failure says something is wrong with
/// *it*, not when Apple's revocation responder simply couldn't be reached.
public enum InstallFailure: Equatable, Sendable {
    /// The revocation (OCSP / CRL) round-trip didn't complete: offline, a captive
    /// portal, a responder that is down or busy. Nothing is known to be wrong with the
    /// bundle, so it stays staged and "Try again" installs it without a re-download.
    case revocationUnreachable
    /// Signature, designated requirement, a *real* revocation, the version or a missing
    /// bundle: the stage can't be trusted.
    case untrusted
    /// The swap itself failed; the installer has already removed the stage.
    case swapFailed

    public var keepsStage: Bool { self == .revocationUnreachable }

    /// Classifies an `OSStatus` from `SecStaticCodeCheckValidity`. Only statuses that
    /// mean "the revocation check could not be completed" keep the stage; a certificate
    /// that *is* revoked (`errSecCertificateRevoked` / `CSSMERR_TP_CERT_REVOKED`, or a
    /// revoked notarization) and every unknown status are `.untrusted` — failing safe.
    /// Both the `errSec…` and the legacy `CSSMERR_APPLETP_…` spelling of each code are
    /// listed, since the trust layer has surfaced either.
    public init(signingStatus status: Int32) {
        self = Self.unreachableStatuses.contains(status) ? .revocationUnreachable : .untrusted
    }

    private static let unreachableStatuses: Set<Int32> = [
        -67636, // errSecNetworkFailure
        -67632, // errSecOCSPUnavailable
        -67643, // errSecOCSPResponderTryLater
        -67642, // errSecOCSPResponderInternalError
        -67635, // errSecIncompleteCertRevocationCheck
        -67616, // errSecCRLServerDown
        -67615, // errSecCRLNotFound
        -67585, // errSecServiceNotAvailable
        -2_147_408_860, // CSSMERR_APPLETP_NETWORK_FAILURE
        -2_147_408_863, // CSSMERR_APPLETP_OCSP_UNAVAILABLE
        -2_147_408_853, // CSSMERR_APPLETP_OCSP_RESP_TRY_LATER
        -2_147_408_861, // CSSMERR_APPLETP_INCOMPLETE_REVOCATION_CHECK
        -2_147_408_882, // CSSMERR_APPLETP_CRL_SERVER_DOWN
        -2_147_408_883, // CSSMERR_APPLETP_CRL_NOT_FOUND
    ]
}
