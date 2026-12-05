import ClaudeMeterCore
import Foundation

/// Bookkeeping around the staged bundle: adopting it at launch, dropping it
/// consistently (or keeping it after a failed install that wasn't its fault), and
/// keeping macOS from killing the app outright while an install waits for the next
/// restart.
extension UpdateService {
    /// A stage left by an earlier run: install it now if the user asked for "next
    /// restart" and the quit-time swap was missed, otherwise offer it again. A stage
    /// for the running version (the quit-time swap worked) is cleaned up.
    func adoptStagedFromDisk() {
        guard let found = installer.loadStaged() else { return }
        switch UpdatePolicy.disposition(of: found, current: currentVersion, latest: nil) {
        case .discard, .replace:
            discardStage(found)
        case .keep:
            staged = found
            state = .ready(found.release)
            if isDeferredToRestart {
                log.notice("pending \(found.release.tagName, privacy: .public) found at launch; installing")
                install()
            } else {
                onUpdateReady?(found.release)
            }
        }
    }

    /// "Restart now" failed. A stage is kept only when the failure says nothing about it
    /// — Apple's revocation responder was unreachable — so "Try again" installs it
    /// without a re-download. Otherwise it is dropped: a failed swap has already deleted
    /// it, and a failed re-verification (bad signature, a revoked certificate, the wrong
    /// version) means it can't be trusted; "Try again" then re-downloads.
    func installFailed(_ release: ReleaseInfo, stage: StagedUpdate, error: Error) {
        let message = error.localizedDescription
        let failure = (error as? UpdateError)?.installFailure ?? .untrusted
        log
            .error(
                "install \(release.tagName, privacy: .public) failed (\(String(describing: failure), privacy: .public)): \(message, privacy: .public)",
            )
        if !failure.keepsStage { discardStage(stage) }
        state = .failed(release, message: message)
        onInstallFailed?(message)
    }

    /// Delete `stage` from disk, forget it if it is the current one, and cancel an
    /// "install on next restart" that named it — so neither a launch nor a quit can
    /// try to install a bundle that is gone.
    func discardStage(_ stage: StagedUpdate) {
        installer.discard(stage)
        if staged == stage { staged = nil }
        if UpdatePolicy.isPendingInstall(settings.pendingInstallVersion, of: stage) {
            settings.pendingInstallVersion = nil
        }
    }

    /// `Info.plist` opts into sudden termination, which lets logout / restart / shutdown
    /// kill the app without `applicationShouldTerminate` — skipping the quit-time swap
    /// of "Install on next restart". Opt out exactly while such an install is pending.
    /// Every path that sets or clears `pendingInstallVersion` goes through `Settings`,
    /// so observing it covers them all.
    func observePendingInstall() {
        pendingInstallObserver = settings.$pendingInstallVersion
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] pending in
                MainActor.assumeIsolated { self?.setSuddenTerminationDisabled(pending) }
            }
    }

    /// Balanced by construction: a call only goes out when the flag actually flips.
    private func setSuddenTerminationDisabled(_ disabled: Bool) {
        guard disabled != suddenTerminationDisabled else { return }
        suddenTerminationDisabled = disabled
        if disabled {
            ProcessInfo.processInfo.disableSuddenTermination()
            log.notice("sudden termination off: an install waits for the next restart")
        } else {
            ProcessInfo.processInfo.enableSuddenTermination()
        }
    }
}
