import Foundation

/// One session `continue` should be typed into: its tab's tty, plus the process that
/// owned that tty when the decision was made (the tty-reuse defense re-checks both
/// right before typing). The caller applies the inter-session stagger.
public struct ResumeTarget: Equatable, Sendable {
    public let sessionID: String
    public let projectName: String
    /// Controlling tty device path, e.g. "/dev/ttys003".
    public let tty: String
    /// PID of the agent process that owned this tty at decision time.
    public let pid: Int32
    /// Working directory of that process at decision time.
    public let cwd: String

    public init(sessionID: String, projectName: String, tty: String, pid: Int32, cwd: String) {
        self.sessionID = sessionID
        self.projectName = projectName
        self.tty = tty
        self.pid = pid
        self.cwd = cwd
    }
}

/// Where a session's `continue` would go, or why it can't go anywhere.
public enum ResumeResolution: Equatable, Sendable {
    case target(ResumeTarget)
    case skip(ResumeSkipReason)
}

public extension AutoResumePlanner {
    /// The session's unique live process (by cwd — two in one folder is ambiguous and
    /// never guessed at), its controlling tty (a real `/dev/tty…` path only), and a
    /// terminal that can be driven. The planner and the Sessions window's test resume
    /// share this; neither the running state nor the cutoff is judged here.
    static func resolve(
        session: SessionUsage,
        processes: [LiveProcess],
        executablePath: (Int32) -> String?,
        parentPID: (Int32) -> Int32,
    ) -> ResumeResolution {
        let matches = processes.filter { $0.cwd == session.projectPath }
        guard matches.count == 1, let proc = matches.first else { return .skip(.noUniqueProcess) }
        guard let tty = proc.tty else { return .skip(.noControllingTTY) }
        // Security: reject anything that is not a real tty device path.
        guard tty.hasPrefix("/dev/tty") else { return .skip(.unexpectedTTY(tty)) }
        let kind = TerminalDetector().detect(startPID: proc.pid,
                                             executablePathForPID: executablePath,
                                             parentPIDForPID: parentPID)
        guard kind.isDrivable else { return .skip(.notDrivable(kind.displayName)) }
        return .target(ResumeTarget(sessionID: session.id, projectName: session.projectName,
                                    tty: tty, pid: proc.pid, cwd: proc.cwd))
    }
}
