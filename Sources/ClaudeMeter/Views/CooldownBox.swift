import ClaudeMeterCore
import SwiftUI

/// "Cooling down": a tool's account-wide window is used up. Shared by Claude's and
/// Codex's dropdown sections; the reminder goes through `LimitAlertTracker`, namespaced
/// per tool, and the button turns into "Reminder set" once clicked for this window.
struct CooldownBox: View {
    let tool: AgentTool
    let window: LimitWindow
    let now: Date
    /// "Remind me when it resets" for `window`.
    let onRemind: (LimitWindow) -> Void

    @Environment(\.textScale) private var scale
    /// The window (id + reset moment) a reminder was scheduled for, so a second click
    /// neither schedules twice nor leaves the user guessing.
    @State private var remindedKey: String?

    var body: some View {
        if let reset = window.bucket.timeUntilReset(now: now) {
            VStack(alignment: .leading, spacing: scale.pt(6)) {
                Text(title).font(scale.font(12, weight: .semibold))
                Text(message(countdown: Formatting.countdown(reset)))
                    .font(scale.font(11)).foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if remindedKey == key {
                    Label("Reminder set", systemImage: "checkmark")
                        .font(scale.font(11)).foregroundColor(.secondary)
                } else {
                    Button("Remind me when it resets") {
                        onRemind(window)
                        remindedKey = key
                    }
                    .font(scale.font(11))
                }
            }
            .padding(scale.pt(8))
            .background(RoundedRectangle(cornerRadius: scale.pt(8)).fill(tint.opacity(0.12)))
        }
    }

    private var key: String {
        "\(window.id)|\(window.bucket.resetsAt?.timeIntervalSince1970 ?? 0)"
    }

    /// Claude keeps its original copy; Codex's names the tool, as it sits beside Claude's.
    private var title: String {
        switch tool {
        case .claude: "Cooling down"
        case .codex: "Codex is cooling down"
        }
    }

    private func message(countdown: String) -> String {
        switch tool {
        case .claude: "Your \(window.phrase) is used up — resets in \(countdown). Good time for a break."
        case .codex: "Codex's \(window.phrase) is used up — resets in \(countdown)."
        }
    }

    private var tint: Color {
        switch tool {
        case .claude: .orange
        case .codex: Color(tool: .codex)
        }
    }
}
