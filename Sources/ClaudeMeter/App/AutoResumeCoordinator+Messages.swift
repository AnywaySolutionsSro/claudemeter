import ClaudeMeterCore
import Foundation
import os

/// User-facing messages and diagnostic logging for `AutoResumeCoordinator`.
extension AutoResumeCoordinator {
    /// The test resume's notification for a session that can't be driven.
    static func testSkipMessage(name: String, reason: ResumeSkipReason) -> String {
        switch reason {
        case .noUniqueProcess: "Test \(name): no unique live terminal found for its folder."
        case let .notDrivable(kind): "Test \(name): \(kind) is not supported (iTerm2 only)."
        case .noControllingTTY, .unexpectedTTY: "Test \(name): no controlling tty."
        case .notRunning, .notEligible, .unconfirmedAttempt: "Test \(name): \(reason.detail)."
        }
    }

    /// A failed resume's one-per-window notification. A timeout is iTerm2 being busy,
    /// not a permission problem.
    static func failureMessage(projectName: String, error: Error) -> String {
        if error as? ResumeError == .timedOut {
            return "Couldn't resume \(projectName): iTerm2 didn't respond in time — retrying quietly."
        }
        return "Couldn't resume \(projectName): \(String(describing: error)) — retrying quietly; "
            + "check System Settings → Privacy & Security → Automation if this persists."
    }

    /// The Codex cutoff format is unverified: when a Codex window is exhausted, log
    /// what each armed session's transcript ends with, so the first real cutoff can
    /// be checked against `CodexCutoffDetector`. Once per blocking window.
    func logCodexTails(_ sessions: [SessionUsage], transcriptTail: (String) -> [String]) {
        for session in sessions {
            let tail = transcriptTail(session.id)
            let verdict = CodexCutoffDetector().classify(tailLines: tail, isRunning: false)
            let last = tail.last.map(Self.entryType) ?? "none"
            log
                .notice(
                    "codex: \(session.projectName, privacy: .public): window exhausted — last entry \(last, privacy: .public), detector says \(String(describing: verdict), privacy: .public)",
                )
        }
    }

    /// `type/payload.type` of one transcript line (content is never logged).
    static func entryType(_ line: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
            return "unparseable"
        }
        let type = object["type"] as? String ?? "?"
        let payloadType = (object["payload"] as? [String: Any])?["type"] as? String
        return payloadType.map { "\(type)/\($0)" } ?? type
    }
}
