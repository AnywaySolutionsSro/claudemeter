@testable import ClaudeMeterCore
import Testing

/// A failed "Restart now" keeps a verified stage only when nothing was wrong with it:
/// the revocation round-trip couldn't reach Apple. Everything else drops it.
struct InstallFailureTests {
    // OSStatus values from Security.framework (SecBase.h / cssmapple.h / cssmerr.h).
    private let errSecNetworkFailure: Int32 = -67636
    private let errSecOCSPUnavailable: Int32 = -67632
    private let errSecOCSPResponderTryLater: Int32 = -67643
    private let errSecIncompleteCertRevocationCheck: Int32 = -67635
    private let errSecCRLServerDown: Int32 = -67616
    private let appleTPNetworkFailure: Int32 = -2_147_408_860
    private let appleTPIncompleteRevocationCheck: Int32 = -2_147_408_861
    private let appleTPOCSPUnavailable: Int32 = -2_147_408_863
    private let errSecCertificateRevoked: Int32 = -67820
    private let cssmTPCertRevoked: Int32 = -2_147_409_652
    private let errSecCSRevokedNotarization: Int32 = -66992
    private let errSecCSReqFailed: Int32 = -67050
    private let errSecCSSignatureFailed: Int32 = -67061

    @Test func anUnreachableRevocationCheckKeepsTheStage() {
        for status in [
            errSecNetworkFailure, errSecOCSPUnavailable, errSecOCSPResponderTryLater,
            errSecIncompleteCertRevocationCheck, errSecCRLServerDown, appleTPNetworkFailure,
            appleTPIncompleteRevocationCheck, appleTPOCSPUnavailable,
        ] {
            #expect(InstallFailure(signingStatus: status) == .revocationUnreachable, "\(status)")
            #expect(InstallFailure(signingStatus: status).keepsStage)
        }
    }

    @Test func aRealRevocationOrABadSignatureDiscardsIt() {
        for status in [
            errSecCertificateRevoked, cssmTPCertRevoked, errSecCSRevokedNotarization,
            errSecCSReqFailed, errSecCSSignatureFailed, -1, 0,
        ] {
            #expect(InstallFailure(signingStatus: status) == .untrusted, "\(status)")
            #expect(!InstallFailure(signingStatus: status).keepsStage)
        }
    }

    @Test func untrustedAndSwapFailuresDiscard() {
        #expect(!InstallFailure.untrusted.keepsStage)
        #expect(!InstallFailure.swapFailed.keepsStage)
    }
}
