import ClaudeMeterCore
import Foundation

// MARK: - Claude alerts

extension AppDelegate {
    /// Claude's live readings go through the same `LimitAlertTracker` as Codex's, so
    /// notification ids and titles (`NotificationIDs`) come from one place. Claude titles
    /// name the tool only once Codex is present, so a Claude-only user sees the pre-Codex
    /// copy.
    func installClaudeAlerts(_ store: UsageStore) {
        store.onLiveReading = { [weak self] snapshot, now, isFirst in
            self?.ingestClaudeReading(snapshot, now: now, isFirst: isFirst)
        }
        store.onExtraUsageAlerts = { [weak self] alerts, usage in
            guard let self, self.settings.extraUsageNotificationsEnabled else { return }
            for alert in alerts {
                self.notifications.notifyExtraUsage(alert, usage: usage)
            }
        }
    }

    /// The first live reading (launch, sign-in) seeds the baseline silently. A hidden
    /// Claude raises no limit alerts, but its baseline still advances and the low-usage
    /// Shortcut still runs — as before the two pipelines were merged. Extra-usage spend
    /// is money, so it notifies whatever is shown.
    private func ingestClaudeReading(_ snapshot: UsageSnapshot, now: Date, isFirst: Bool) {
        if isFirst { limitAlerts.resetBaseline(tool: .claude) }
        let events = limitAlerts.ingest(tool: .claude, snapshot: snapshot, now: now,
                                        notify: toolVisibility.showsClaude)
        // Several windows can cross in one reading; the Shortcut still runs once.
        if LimitEvents.isRunningLow(events) { ShortcutRunner.run(settings.lowUsageShortcut) }
    }
}
