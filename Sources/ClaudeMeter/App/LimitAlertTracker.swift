import ClaudeMeterCore
import Foundation

/// Turns consecutive limit readings of one tool into notifications — Claude's and
/// Codex's alike.
///
/// Each tool keeps its own baseline, and the first reading of a run seeds it silently:
/// a launch at already-high usage, or a days-old reading, must not read as a crossing.
/// It must therefore only ever be fed live readings (Claude: `UsageStore.onLiveReading`,
/// never the launch-time cache); a sign-out or a hidden Codex resets the baseline.
@MainActor
final class LimitAlertTracker {
    private let settings: Settings
    private let notifications: NotificationManager
    /// Whether Codex is on this machine, which decides if Claude's titles name the tool.
    private let codexPresent: @MainActor () -> Bool
    private var previous: [AgentTool: UsageSnapshot] = [:]

    init(settings: Settings, notifications: NotificationManager, codexPresent: @escaping @MainActor () -> Bool) {
        self.settings = settings
        self.notifications = notifications
        self.codexPresent = codexPresent
    }

    /// Advances `tool`'s baseline to `snapshot` and notifies what changed since the
    /// last reading — when that tool's alerts are on and `notify` (false while Claude is
    /// hidden). Returns the events either way, for the low-usage Shortcut.
    @discardableResult
    func ingest(tool: AgentTool, snapshot: UsageSnapshot, now: Date, notify: Bool = true) -> [LimitEvent] {
        let baseline = previous[tool]
        previous[tool] = snapshot
        let events = LimitEvents.detect(previous: baseline, current: snapshot, now: now)
        guard notify, isEnabled(tool) else { return events }
        for event in events {
            switch event {
            case let .reset(window):
                notifications.notifyRefill(window, tool: tool, codexPresent: codexPresent())
            case let .crossed(threshold, window, eta):
                notifications.notifyThreshold(
                    threshold, window: window, etaToReset: eta, tool: tool, codexPresent: codexPresent(),
                )
            }
        }
        return events
    }

    /// Forget `tool`'s baseline, so its next reading seeds silently (sign-out, a hidden tool).
    func resetBaseline(tool: AgentTool) {
        previous[tool] = nil
    }

    /// "Remind me when it resets" for a tool's window, namespaced so Claude's and
    /// Codex's reminders never replace each other.
    func scheduleResetReminder(tool: AgentTool, window: LimitWindow) {
        guard let resetAt = window.bucket.resetsAt else { return }
        notifications.scheduleResetReminder(at: resetAt, for: window, tool: tool, codexPresent: codexPresent())
    }

    private func isEnabled(_ tool: AgentTool) -> Bool {
        switch tool {
        case .claude: settings.notificationsEnabled
        case .codex: settings.codexNotificationsEnabled
        }
    }
}
