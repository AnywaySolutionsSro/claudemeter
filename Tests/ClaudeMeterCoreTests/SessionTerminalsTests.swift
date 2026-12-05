@testable import ClaudeMeterCore
import Foundation
import Testing

/// The unique-process-by-cwd rule and the per-scan terminal kinds / armable set.
struct SessionTerminalsTests {
    private let now = Date(timeIntervalSince1970: 10_000)

    private func session(_ id: String, cwd: String, running: RunningState = .running,
                         origin: SessionOrigin = .cli) -> SessionUsage {
        SessionUsage(id: id, origin: origin, projectPath: cwd, models: [], tokens: .zero, messageCount: 1,
                     firstActivity: now, lastActivity: now, burnRate: 0, running: running)
    }

    private let processes = [
        LiveProcess(pid: 1, cwd: "/solo", tty: "/dev/ttys001", ppid: 100),
        LiveProcess(pid: 2, cwd: "/shared", tty: "/dev/ttys002", ppid: 100),
        LiveProcess(pid: 3, cwd: "/shared", tty: "/dev/ttys003", ppid: 100),
        LiveProcess(pid: 4, cwd: "/ghostty", tty: "/dev/ttys004", ppid: 200),
    ]

    @Test func indexMatchesOnlyAUniqueProcess() {
        let index = SessionProcessIndex(processes: processes)
        #expect(index.process(forCwd: "/solo")?.pid == 1)
        #expect(index.process(forCwd: "/shared") == nil)
        #expect(index.matchCount(forCwd: "/shared") == 2)
        #expect(index.matchCount(forCwd: "/none") == 0)
        let kind = index.terminalKind(forCwd: "/shared", detector: TerminalDetector(),
                                      paths: { _ in nil }, parents: { _ in 0 })
        #expect(kind == .unknown)
    }

    @Test func kindsCoverRunningSessionsWithAUniqueProcessOnly() {
        let sessions = [
            session("solo", cwd: "/solo"), session("shared", cwd: "/shared"),
            session("idle", cwd: "/solo", running: .idle), session("ghost", cwd: "/ghostty"),
        ]
        var walked: [Int32] = []
        let kinds = SessionTerminals.kinds(sessions: sessions, processes: processes) { pid in
            walked.append(pid)
            return pid == 1 ? .iTerm2 : .ghostty
        }
        #expect(kinds == ["solo": .iTerm2, "ghost": .ghostty])
        #expect(walked.sorted() == [1, 4]) // one walk per running, uniquely matched session
    }

    @Test func armableNeedsADrivableTerminalAndTheToolsOwnRule() {
        let sessions = [session("a", cwd: "/a"), session("b", cwd: "/b"), session("c", cwd: "/c")]
        let kinds: [String: TerminalKind] = ["a": .iTerm2, "b": .ghostty, "c": .iTerm2]
        #expect(SessionTerminals.armableIDs(sessions: sessions, kinds: kinds) == ["a", "c"])
        #expect(SessionTerminals.armableIDs(sessions: sessions, kinds: kinds) { $0.id != "a" } == ["c"])
    }
}
