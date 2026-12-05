import ClaudeMeterCore
import Foundation

/// Bookkeeping around the staged bundle: dropping it consistently, and keeping macOS
/// from killing the app outright while an install waits for the next restart.
extension UpdateService {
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
