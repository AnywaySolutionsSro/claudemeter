@testable import ClaudeMeterCore
import Foundation
import Testing

/// `AutoResumePlanner.resolve` is the one session → (process, tty, terminal) gate the
/// planner and the Sessions window's test resume share.
struct ResumeResolutionTests {
    private let base = Date(timeIntervalSince1970: 1_000_000)
    private let iTerm: (Int32) -> String? = { _ in "/Applications/iTerm.app/Contents/MacOS/iTerm2" }
    private let terminalApp: (Int32) -> String? = { _ in
        "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"
    }

    private let rootParent: (Int32) -> Int32 = { _ in 1 }

    private func session(_ id: String = "s1", path: String = "/p1") -> SessionUsage {
        SessionUsage(id: id, origin: .cli, projectPath: path, models: ["m"],
                     tokens: TokenBreakdown(input: 0, output: 0, cacheCreation: 0, cacheRead: 0),
                     messageCount: 1, firstActivity: base, lastActivity: base, burnRate: 0,
                     running: .running)
    }

    private func proc(_ pid: Int32, cwd: String = "/p1", tty: String? = "/dev/ttys001") -> LiveProcess {
        LiveProcess(pid: pid, cwd: cwd, tty: tty, ppid: 1)
    }

    private func resolve(_ processes: [LiveProcess],
                         exec: ((Int32) -> String?)? = nil) -> ResumeResolution {
        AutoResumePlanner.resolve(session: session(), processes: processes,
                                  executablePath: exec ?? iTerm, parentPID: rootParent)
    }

    @Test func aUniqueITermProcessResolvesToATarget() {
        let expected = ResumeTarget(sessionID: "s1", projectName: session().projectName,
                                    tty: "/dev/ttys001", pid: 10, cwd: "/p1")
        #expect(resolve([proc(10), proc(11, cwd: "/elsewhere")]) == .target(expected))
    }

    @Test func noOrAmbiguousProcessIsSkipped() {
        #expect(resolve([]) == .skip(.noUniqueProcess))
        #expect(resolve([proc(10), proc(11)]) == .skip(.noUniqueProcess))
    }

    @Test func aMissingOrForeignTTYIsSkipped() {
        #expect(resolve([proc(10, tty: nil)]) == .skip(.noControllingTTY))
        #expect(resolve([proc(10, tty: "/dev/null")]) == .skip(.unexpectedTTY("/dev/null")))
    }

    @Test func aTerminalThatCannotBeDrivenIsSkipped() {
        guard case let .skip(.notDrivable(name)) = resolve([proc(10)], exec: terminalApp) else {
            Issue.record("expected notDrivable")
            return
        }
        #expect(!name.isEmpty)
    }
}
