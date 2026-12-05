import Foundation

/// Correlates a session (identified by its project cwd) to the single live
/// process in that directory. If two or more processes share a cwd, the match is
/// ambiguous and there is no process — never risk typing into the wrong tab. The
/// one place this rule lives: the scanners' armable sets, the Sessions window and
/// auto-resume all go through it.
public struct SessionProcessIndex: Sendable {
    private let byCwd: [String: [LiveProcess]]

    public init(processes: [LiveProcess]) {
        byCwd = Dictionary(grouping: processes, by: \.cwd)
    }

    /// The one live process in `cwd`, or `nil` (none, or ambiguous).
    public func process(forCwd cwd: String) -> LiveProcess? {
        guard let matches = byCwd[cwd], matches.count == 1 else { return nil }
        return matches[0]
    }

    /// How many live processes share this cwd (0 = none, 2+ = ambiguous).
    public func matchCount(forCwd cwd: String) -> Int {
        byCwd[cwd]?.count ?? 0
    }

    public func terminalKind(
        forCwd cwd: String,
        detector: TerminalDetector,
        paths: (Int32) -> String?,
        parents: (Int32) -> Int32,
    ) -> TerminalKind {
        guard let proc = process(forCwd: cwd) else { return .unknown }
        return detector.detect(startPID: proc.pid, executablePathForPID: paths, parentPIDForPID: parents)
    }
}

/// Which terminal owns each running session, and which sessions may be armed —
/// computed once per scan, off the main actor.
public enum SessionTerminals {
    /// The owning terminal of every running session mapped to exactly one live
    /// process by cwd: one parent-chain walk per such session. Sessions missing
    /// here have no unique process (their kind is `.unknown`).
    public static func kinds(
        sessions: [SessionUsage],
        processes: [LiveProcess],
        detect: (Int32) -> TerminalKind,
    ) -> [String: TerminalKind] {
        let index = SessionProcessIndex(processes: processes)
        var kinds: [String: TerminalKind] = [:]
        for session in sessions where session.running == .running {
            guard let process = index.process(forCwd: session.projectPath) else { continue }
            kinds[session.id] = detect(process.pid)
        }
        return kinds
    }

    /// Sessions that may be armed for auto-resume, in `sessions` order: running,
    /// mapped to exactly one live process, whose terminal is drivable (iTerm2), and
    /// passing the tool's own `eligible` rule.
    public static func armableIDs(
        sessions: [SessionUsage],
        kinds: [String: TerminalKind],
        eligible: (SessionUsage) -> Bool = { _ in true },
    ) -> [String] {
        sessions.filter { kinds[$0.id]?.isDrivable == true && eligible($0) }.map(\.id)
    }
}
